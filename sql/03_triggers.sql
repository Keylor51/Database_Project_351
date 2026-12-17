-- 03_triggers.sql — triggers of Ladin Tickets.
--
-- The four required triggers (scenario S4):
--   1. trg_seat_history_apply   AFTER INSERT on seat_status_history: applies the change to the seat's
--                               current status and to performance.seats_remaining; rejects a change
--                               that is not allowed from the seat's current status (BR1, BR6)
--   2. trg_booking_status       BEFORE UPDATE OF status on booking: rejects invalid transitions (BR3)
--   3. trg_booking_line_price   BEFORE INSERT on booking_line: fills the ticket price from the price
--      trg_booking_line_totals  list if not given; AFTER INSERT/UPDATE/DELETE keeps the booking total
--                               up to date (BR4, BR9)
--   4. trg_audit_price_list,    audit trigger: price-list and contract-term changes go to audit_log
--      trg_audit_organizer      with old and new values (jsonb), the user and the time (BR11)
-- Further integrity triggers: seat map counter, seat release on EXPIRED/CANCELLED (BR3), promo-code
-- limits (BR5), payments (BR9), refunds (BR8), check-ins (BR3), append-only history (BR6),
-- usher assignments, and the total specialization of events.

SET search_path = ticket;

-- =============================================================================================
-- Seat map counter: a new seat_status row that is AVAILABLE adds one available seat.
-- Statement level with a transition table: one UPDATE per performance, also for 25,000 rows.
-- =============================================================================================
CREATE FUNCTION trg_seat_status_count() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
BEGIN
    UPDATE performance p
    SET seats_remaining = p.seats_remaining + n.available
    FROM (SELECT performance_id, count(*) FILTER (WHERE status = 'AVAILABLE') AS available
          FROM new_rows GROUP BY performance_id) n
    WHERE p.performance_id = n.performance_id AND n.available > 0;
    RETURN NULL;
END $$;

CREATE TRIGGER trg_seat_status_count
AFTER INSERT ON seat_status
REFERENCING NEW TABLE AS new_rows
FOR EACH STATEMENT EXECUTE FUNCTION trg_seat_status_count();

-- =============================================================================================
-- Trigger 1 (BR1, BR6): a history row is the only way to change a seat's status.
-- Allowed changes, checked against the seat's CURRENT status (row locked):
--   INIT     -> seat map row must be AVAILABLE (counted by trg_seat_status_count)
--   HOLD     AVAILABLE -> HELD   (booking becomes the holder)
--   SALE     HELD -> SOLD        (only by the booking that holds it)
--   RELEASE  HELD/SOLD -> AVAILABLE (only by the booking that holds it)
--   BLOCK    AVAILABLE -> BLOCKED
--   UNBLOCK  BLOCKED -> AVAILABLE
-- The history row's old_status must equal the current status, so the history always explains
-- the seat map. seats_remaining changes by +1 / -1 when a seat becomes / stops being AVAILABLE.
-- =============================================================================================
CREATE FUNCTION trg_seat_history_apply() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
DECLARE
    v_status seat_status_t;
    v_holder integer;
    v_ok     boolean;
BEGIN
    SELECT status, booking_id INTO v_status, v_holder
    FROM seat_status
    WHERE performance_id = NEW.performance_id AND seat_id = NEW.seat_id
    FOR UPDATE;

    IF NEW.action = 'INIT' THEN
        IF v_status <> 'AVAILABLE' THEN
            RAISE EXCEPTION 'seat % of performance % is %, INIT is only allowed for a new AVAILABLE seat',
                seat_label(NEW.seat_id), NEW.performance_id, seat_state_text(v_status, v_holder);
        END IF;
        RETURN NULL;                                       -- already counted when the row was created
    END IF;

    IF NEW.old_status <> v_status THEN
        RAISE EXCEPTION 'history row for seat % of performance % says old status %, but the seat is %',
            seat_label(NEW.seat_id), NEW.performance_id, NEW.old_status, seat_state_text(v_status, v_holder);
    END IF;

    v_ok := CASE NEW.action
        WHEN 'HOLD'    THEN v_status = 'AVAILABLE'
        WHEN 'SALE'    THEN v_status = 'HELD' AND v_holder = NEW.booking_id
        WHEN 'RELEASE' THEN v_status IN ('HELD', 'SOLD') AND v_holder = NEW.booking_id
        WHEN 'BLOCK'   THEN v_status = 'AVAILABLE'
        WHEN 'UNBLOCK' THEN v_status = 'BLOCKED'
    END;
    IF NOT v_ok THEN
        RAISE EXCEPTION 'seat % of performance % is %, cannot % it%',
            seat_label(NEW.seat_id), NEW.performance_id, seat_state_text(v_status, v_holder),
            lower(NEW.action::text),
            CASE WHEN NEW.booking_id IS NOT NULL THEN ' for booking ' || NEW.booking_id ELSE '' END;
    END IF;

    UPDATE seat_status
    SET status     = NEW.new_status,
        booking_id = CASE WHEN NEW.new_status IN ('HELD', 'SOLD') THEN NEW.booking_id END,
        updated_at = NEW.changed_at
    WHERE performance_id = NEW.performance_id AND seat_id = NEW.seat_id;

    IF (NEW.new_status = 'AVAILABLE') <> (v_status = 'AVAILABLE') THEN
        UPDATE performance
        SET seats_remaining = seats_remaining + CASE WHEN NEW.new_status = 'AVAILABLE' THEN 1 ELSE -1 END
        WHERE performance_id = NEW.performance_id;          -- CHECK (seats_remaining >= 0): BR1
    END IF;
    RETURN NULL;
END $$;

CREATE TRIGGER trg_seat_history_apply
AFTER INSERT ON seat_status_history
FOR EACH ROW EXECUTE FUNCTION trg_seat_history_apply();

-- The history is append-only: rows are never changed (deleted only with their performance, BR10).
CREATE FUNCTION trg_history_append_only() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'seat_status_history is append-only: history row % cannot be changed', OLD.history_id;
END $$;

CREATE TRIGGER trg_history_append_only
BEFORE UPDATE ON seat_status_history
FOR EACH ROW EXECUTE FUNCTION trg_history_append_only();

-- =============================================================================================
-- Trigger 2 (BR3): booking status transitions
--   HELD -> CONFIRMED | EXPIRED | CANCELLED,   CONFIRMED -> CHECKED_IN | CANCELLED
-- It also stamps confirmed_at / closed_at.
-- =============================================================================================
CREATE FUNCTION trg_booking_status() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
DECLARE
    v_allowed booking_status_t[];
BEGIN
    v_allowed := CASE OLD.status
        WHEN 'HELD'      THEN ARRAY['CONFIRMED', 'EXPIRED', 'CANCELLED']::booking_status_t[]
        WHEN 'CONFIRMED' THEN ARRAY['CHECKED_IN', 'CANCELLED']::booking_status_t[]
        ELSE ARRAY[]::booking_status_t[] END;
    IF NOT (NEW.status = ANY (v_allowed)) THEN
        RAISE EXCEPTION 'booking %: status change % -> % is not allowed (allowed from %: %)',
            OLD.booking_id, OLD.status, NEW.status, OLD.status,
            CASE WHEN cardinality(v_allowed) = 0 THEN 'none, it is final' ELSE array_to_string(v_allowed, ', ') END
            USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.status = 'CONFIRMED' THEN
        NEW.confirmed_at := coalesce(NEW.confirmed_at, now());
    ELSIF NEW.status IN ('EXPIRED', 'CANCELLED') THEN
        NEW.closed_at := coalesce(NEW.closed_at, now());
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_booking_status
BEFORE UPDATE OF status ON booking
FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION trg_booking_status();

-- EXPIRED and CANCELLED release every seat the booking still holds (RELEASE history rows, BR3).
CREATE FUNCTION trg_booking_release() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
BEGIN
    INSERT INTO seat_status_history (performance_id, seat_id, action, old_status, new_status, booking_id, changed_by)
    SELECT ss.performance_id, ss.seat_id, 'RELEASE', ss.status, 'AVAILABLE', NEW.booking_id, caller()
    FROM seat_status ss
    WHERE ss.performance_id = NEW.performance_id AND ss.booking_id = NEW.booking_id
    ORDER BY ss.seat_id;
    RETURN NULL;
END $$;

CREATE TRIGGER trg_booking_release
AFTER UPDATE OF status ON booking
FOR EACH ROW WHEN (NEW.status IN ('EXPIRED', 'CANCELLED') AND OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION trg_booking_release();

-- =============================================================================================
-- Trigger 3 (BR4, BR9): price of a new ticket and the booking total
-- =============================================================================================
CREATE FUNCTION trg_booking_line_price() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
DECLARE
    v_perf     integer;
    v_hall     integer;
    v_shall    integer;
    v_category smallint;
    v_price    numeric(10,2);
BEGIN
    SELECT b.performance_id, p.hall_id INTO v_perf, v_hall
    FROM booking b JOIN performance p ON p.performance_id = b.performance_id
    WHERE b.booking_id = NEW.booking_id;
    SELECT sc.hall_id, sc.category_id INTO v_shall, v_category
    FROM seat s JOIN section sc ON sc.section_id = s.section_id WHERE s.seat_id = NEW.seat_id;
    IF v_shall IS DISTINCT FROM v_hall THEN
        RAISE EXCEPTION 'seat % is not in hall % of performance % (booking %)',
            coalesce(seat_label(NEW.seat_id), 'id ' || NEW.seat_id), v_hall, v_perf, NEW.booking_id;
    END IF;
    IF NEW.unit_price IS NULL THEN                       -- price at the time of booking (BR4)
        SELECT price INTO v_price FROM price_list WHERE performance_id = v_perf AND category_id = v_category;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'performance % has no price for ticket category % (seat %)',
                v_perf, v_category, seat_label(NEW.seat_id);
        END IF;
        NEW.unit_price := v_price;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_booking_line_price
BEFORE INSERT ON booking_line
FOR EACH ROW EXECUTE FUNCTION trg_booking_line_price();

CREATE FUNCTION trg_booking_line_totals() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
BEGIN
    PERFORM recalc_booking(CASE WHEN TG_OP = 'DELETE' THEN OLD.booking_id ELSE NEW.booking_id END);
    RETURN NULL;
END $$;

CREATE TRIGGER trg_booking_line_totals
AFTER INSERT OR DELETE OR UPDATE OF unit_price ON booking_line
FOR EACH ROW EXECUTE FUNCTION trg_booking_line_totals();

-- =============================================================================================
-- Promo codes (BR5): validity period and max_redemptions, counted over the redemption rows.
-- The promo_code row is locked FOR UPDATE first, so two concurrent redemptions of the same code
-- are serialized and the second one counts the first one's row (experiment G2.4).
-- =============================================================================================
CREATE FUNCTION trg_promo_redemption_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
DECLARE
    pc     promo_code%ROWTYPE;
    v_used integer;
BEGIN
    SELECT * INTO pc FROM promo_code WHERE promo_code_id = NEW.promo_code_id FOR UPDATE;
    IF NEW.redeemed_at NOT BETWEEN pc.valid_from AND pc.valid_to THEN
        RAISE EXCEPTION 'promo code % is valid from % to %, it cannot be redeemed at % (booking %)',
            pc.code, pc.valid_from, pc.valid_to, NEW.redeemed_at, NEW.booking_id;
    END IF;
    SELECT count(*) INTO v_used FROM promo_redemption WHERE promo_code_id = NEW.promo_code_id;
    IF v_used >= pc.max_redemptions THEN
        RAISE EXCEPTION 'promo code % has been redeemed % of % times, booking % cannot use it',
            pc.code, v_used, pc.max_redemptions, NEW.booking_id;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_promo_redemption_check
BEFORE INSERT OR UPDATE ON promo_redemption
FOR EACH ROW EXECUTE FUNCTION trg_promo_redemption_check();

CREATE TRIGGER trg_promo_redemption_totals
AFTER INSERT OR DELETE ON promo_redemption
FOR EACH ROW EXECUTE FUNCTION trg_booking_line_totals();

-- =============================================================================================
-- Payments (BR9) and refunds (BR8). The booking row is locked, so concurrent payments of one
-- booking are checked one after the other.
-- =============================================================================================
CREATE FUNCTION trg_payment_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
DECLARE
    v_total numeric(10,2);
    v_paid  numeric(10,2);
BEGIN
    SELECT total INTO v_total FROM booking WHERE booking_id = NEW.booking_id FOR UPDATE;
    SELECT coalesce(sum(amount), 0) INTO v_paid FROM payment
    WHERE booking_id = NEW.booking_id AND payment_id IS DISTINCT FROM NEW.payment_id;
    IF v_paid + NEW.amount > v_total THEN
        RAISE EXCEPTION 'booking % has a total of % and % is already paid; a payment of % would exceed the total',
            NEW.booking_id, v_total, v_paid, NEW.amount USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_payment_check
BEFORE INSERT OR UPDATE OF amount, booking_id ON payment
FOR EACH ROW EXECUTE FUNCTION trg_payment_check();

CREATE FUNCTION trg_refund_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
DECLARE
    v_status   booking_status_t;
    v_paid     numeric(10,2);
    v_refunded numeric(10,2);
BEGIN
    SELECT status INTO v_status FROM booking WHERE booking_id = NEW.booking_id FOR UPDATE;
    IF v_status <> 'CANCELLED' THEN
        RAISE EXCEPTION 'booking % is %, only a CANCELLED booking can be refunded', NEW.booking_id, v_status;
    END IF;
    SELECT coalesce(sum(amount), 0) INTO v_paid FROM payment WHERE booking_id = NEW.booking_id;
    SELECT coalesce(sum(amount), 0) INTO v_refunded FROM refund
    WHERE booking_id = NEW.booking_id AND refund_id IS DISTINCT FROM NEW.refund_id;
    IF v_refunded + NEW.amount > v_paid THEN
        RAISE EXCEPTION 'booking % was paid % and % is already refunded; a refund of % would exceed the payments',
            NEW.booking_id, v_paid, v_refunded, NEW.amount USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_refund_check
BEFORE INSERT OR UPDATE OF amount, booking_id ON refund
FOR EACH ROW EXECUTE FUNCTION trg_refund_check();

-- =============================================================================================
-- Check-ins (BR3): only for CONFIRMED / CHECKED_IN bookings (at most once per ticket = PK);
-- the first check-in turns the booking CHECKED_IN.
-- =============================================================================================
CREATE FUNCTION trg_check_in_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
DECLARE
    v_status booking_status_t;
BEGIN
    SELECT status INTO v_status FROM booking WHERE booking_id = NEW.booking_id FOR UPDATE;
    IF v_status NOT IN ('CONFIRMED', 'CHECKED_IN') THEN
        RAISE EXCEPTION 'booking % is %, only CONFIRMED or CHECKED_IN bookings can be checked in',
            NEW.booking_id, v_status;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_check_in_check
BEFORE INSERT ON check_in
FOR EACH ROW EXECUTE FUNCTION trg_check_in_check();

CREATE FUNCTION trg_check_in_status() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
BEGIN
    UPDATE booking SET status = 'CHECKED_IN'
    WHERE booking_id = NEW.booking_id AND status = 'CONFIRMED';
    RETURN NULL;
END $$;

CREATE TRIGGER trg_check_in_status
AFTER INSERT ON check_in
FOR EACH ROW EXECUTE FUNCTION trg_check_in_status();

-- =============================================================================================
-- Trigger 4 (BR11): audit of price-list prices and organizers' contract terms.
-- SECURITY DEFINER: the event planner or finance officer who changes the data has no privilege on
-- audit_log (nobody but the trigger can write it). The user recorded is caller(): the role that
-- made the change, also when it ran SET ROLE or a procedure.
-- =============================================================================================
CREATE FUNCTION trg_audit() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
DECLARE
    v_key  jsonb;
    v_old  jsonb;
    v_new  jsonb;
BEGIN
    IF TG_TABLE_NAME = 'price_list' THEN
        v_key := jsonb_build_object('performance_id', coalesce(NEW.performance_id, OLD.performance_id),
                                    'category_id',    coalesce(NEW.category_id, OLD.category_id));
        IF TG_OP <> 'INSERT' THEN v_old := jsonb_build_object('price', OLD.price); END IF;
        IF TG_OP <> 'DELETE' THEN v_new := jsonb_build_object('price', NEW.price); END IF;
    ELSE  -- organizer contract terms
        v_key := jsonb_build_object('organizer_id', coalesce(NEW.organizer_id, OLD.organizer_id));
        v_old := jsonb_build_object('commission_rate', OLD.commission_rate, 'contract_fee', OLD.contract_fee,
                                    'contract_start', OLD.contract_start, 'contract_end', OLD.contract_end);
        v_new := jsonb_build_object('commission_rate', NEW.commission_rate, 'contract_fee', NEW.contract_fee,
                                    'contract_start', NEW.contract_start, 'contract_end', NEW.contract_end);
    END IF;
    IF v_old IS DISTINCT FROM v_new THEN
        INSERT INTO audit_log (table_name, operation, row_key, old_value, new_value, changed_by, changed_at)
        VALUES (TG_TABLE_NAME, TG_OP, v_key, v_old, v_new, caller(), now());
    END IF;
    RETURN NULL;
END $$;

-- Prices: changes and deletions of single rows. (Rows deleted together with their performance,
-- BR10, are logged too; new price lists of new performances are not changes and are not logged.)
CREATE TRIGGER trg_audit_price_list
AFTER UPDATE OF price OR DELETE ON price_list
FOR EACH ROW EXECUTE FUNCTION trg_audit();

CREATE TRIGGER trg_audit_organizer
AFTER UPDATE OF commission_rate, contract_fee, contract_start, contract_end ON organizer
FOR EACH ROW EXECUTE FUNCTION trg_audit();

-- =============================================================================================
-- Usher assignments: the section must belong to the hall of the performance, and the staff
-- member must be an usher of that hall's venue.
-- =============================================================================================
CREATE FUNCTION trg_usher_assignment_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
DECLARE
    v_hall   integer;
    v_venue  integer;
    v_shall  integer;
    v_job    staff_job_t;
    v_uvenue integer;
BEGIN
    SELECT p.hall_id, h.venue_id INTO v_hall, v_venue
    FROM performance p JOIN hall h ON h.hall_id = p.hall_id WHERE p.performance_id = NEW.performance_id;
    SELECT hall_id INTO v_shall FROM section WHERE section_id = NEW.section_id;
    IF v_shall IS DISTINCT FROM v_hall THEN
        RAISE EXCEPTION 'section % is in hall %, but performance % is in hall %',
            NEW.section_id, v_shall, NEW.performance_id, v_hall;
    END IF;
    SELECT job, venue_id INTO v_job, v_uvenue FROM staff WHERE staff_id = NEW.staff_id;
    IF v_job IS DISTINCT FROM 'USHER' OR v_uvenue IS DISTINCT FROM v_venue THEN
        RAISE EXCEPTION 'staff member % (%, venue %) is not an usher of venue %',
            NEW.staff_id, v_job, v_uvenue, v_venue;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_usher_assignment_check
BEFORE INSERT OR UPDATE ON usher_assignment
FOR EACH ROW EXECUTE FUNCTION trg_usher_assignment_check();

-- =============================================================================================
-- Specialization is total: at COMMIT every event has exactly one subtype row (the composite FK
-- (event_id, kind) already makes the subtypes disjoint). Deferred, because the event row has to be
-- inserted before its subtype row.
-- =============================================================================================
CREATE FUNCTION trg_event_subtype() RETURNS trigger
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM event WHERE event_id = NEW.event_id)
       AND NOT EXISTS (SELECT 1 FROM concert        WHERE event_id = NEW.event_id)
       AND NOT EXISTS (SELECT 1 FROM theatre_play   WHERE event_id = NEW.event_id)
       AND NOT EXISTS (SELECT 1 FROM film_screening WHERE event_id = NEW.event_id) THEN
        RAISE EXCEPTION 'event % (%) has no % row; every event needs its subtype row', NEW.event_id, NEW.kind,
            CASE NEW.kind WHEN 'CONCERT' THEN 'concert' WHEN 'THEATRE' THEN 'theatre_play' ELSE 'film_screening' END;
    END IF;
    RETURN NULL;
END $$;

CREATE CONSTRAINT TRIGGER trg_event_subtype
AFTER INSERT OR UPDATE OF kind ON event
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION trg_event_subtype();
