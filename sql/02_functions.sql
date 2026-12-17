-- 02_functions.sql — functions and procedures of Ladin Tickets.
--
-- Required (scenario S4):
--   functions   seat_map(performance_id)            table function: seat label, section, category, price, status
--               booking_total(booking_id)           total computed from the lines (BR9)
--               promo_uses_left(promo_code_id)      redemptions still possible (BR5)
--   procedures  hold_seats(booking_id, seat_ids)
--               confirm_booking(booking_id)
--               check_in_ticket(booking_id, line_no, gate)
--               move_booking(booking_id, new_performance_id, new_seat_ids)   new_seat_ids[i] = new seat of line i
-- Helpers used by the clerk-like roles: create_booking, apply_promo, cancel_booking, expire_holds,
-- record_payment, record_refund, create_seat_map, block_seats, unblock_seats.
--
-- Every procedure is SECURITY DEFINER with SET search_path = ticket, pg_temp, and is owned by the
-- NOLOGIN role ticket_admin (sql/05_security.sql). Clerk-like roles have no write privilege on the
-- balance tables (seat_status, performance.seats_remaining): they change them only by calling these
-- procedures, which run with ticket_admin's privileges and check every business rule first.
-- Why the fixed search_path matters: a SECURITY DEFINER routine runs with its owner's rights. If it
-- used the caller's search_path, a caller could create e.g. pg_temp.seat_status or a function
-- named like one we call, and make the routine run the caller's object with the owner's rights.
-- "ticket, pg_temp" resolves every name in our schema first and puts pg_temp last.
--
-- Every procedure is one atomic unit: CALL runs as one statement, so any RAISE undoes everything
-- the procedure did before it (sql/20_tests.sql, test G1, shows it for hold_seats and move_booking).
--
-- Times: all checks use now() = start time of the current transaction.

SET search_path = ticket;

-- =============================================================================================
-- Small helpers
-- =============================================================================================

-- The database role the request comes from, also inside a SECURITY DEFINER routine and after
-- SET ROLE: current_user would be the routine's owner there, but the "role" setting keeps the
-- role chosen with SET ROLE ('none' when there was no SET ROLE, then the login user counts).
CREATE FUNCTION caller() RETURNS text
LANGUAGE sql STABLE
RETURN CASE WHEN current_setting('role') IN ('none', '') THEN session_user::text
            ELSE current_setting('role') END;

-- Staff member that belongs to the calling database user (staff.login_name), or NULL.
CREATE FUNCTION caller_staff_id() RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ticket, pg_temp
RETURN (SELECT staff_id FROM staff WHERE login_name = caller());

-- Venue of the calling staff member (used by the row-level security policies), or NULL.
CREATE FUNCTION caller_venue_id() RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ticket, pg_temp
RETURN (SELECT venue_id FROM staff WHERE login_name = caller());

-- true when the caller may act for any staff member (administrators and superusers)
CREATE FUNCTION caller_is_admin() RETURNS boolean
LANGUAGE sql STABLE
RETURN pg_has_role(caller(), 'ticket_admin', 'MEMBER');

-- Printed label of a seat as on the ticket: section code - row - number, e.g. PAR-C12
CREATE FUNCTION seat_label(p_seat_id integer) RETURNS text
LANGUAGE sql STABLE SET search_path = ticket, pg_temp
RETURN (SELECT sc.code || '-' || s.row_label || s.seat_no
        FROM seat s JOIN section sc ON sc.section_id = s.section_id
        WHERE s.seat_id = p_seat_id);

-- Text for error messages: "SOLD to booking 553", "HELD by booking 553", "BLOCKED", "AVAILABLE"
CREATE FUNCTION seat_state_text(p_status seat_status_t, p_booking_id integer) RETURNS text
LANGUAGE sql IMMUTABLE
RETURN CASE p_status WHEN 'SOLD' THEN 'SOLD to booking ' || p_booking_id
                     WHEN 'HELD' THEN 'HELD by booking ' || p_booking_id
                     ELSE p_status::text END;

-- Recomputes the stored amounts of a booking from its lines and its promo code (BR9).
-- Called by the triggers on booking_line and promo_redemption.
CREATE FUNCTION recalc_booking(p_booking_id integer) RETURNS void
LANGUAGE plpgsql SET search_path = ticket, pg_temp AS $$
DECLARE
    v_subtotal numeric(10,2);
    v_tickets  integer;
    v_pct      numeric(5,2);
    v_discount numeric(10,2);
    v_fee      numeric(10,2);
    v_vat      numeric(10,2);
BEGIN
    SELECT coalesce(sum(unit_price), 0), count(*) INTO v_subtotal, v_tickets
    FROM booking_line WHERE booking_id = p_booking_id;

    SELECT pc.discount_pct INTO v_pct
    FROM promo_redemption r JOIN promo_code pc ON pc.promo_code_id = r.promo_code_id
    WHERE r.booking_id = p_booking_id;

    v_discount := round(v_subtotal * coalesce(v_pct, 0) / 100, 2);
    v_fee      := 10.00 * v_tickets;
    v_vat      := round((v_subtotal - v_discount + v_fee) * 0.20, 2);

    UPDATE booking
    SET subtotal = v_subtotal, discount = v_discount, service_fee = v_fee, vat = v_vat,
        total = v_subtotal - v_discount + v_fee + v_vat
    WHERE booking_id = p_booking_id
      AND (subtotal, discount, service_fee, vat) IS DISTINCT FROM (v_subtotal, v_discount, v_fee, v_vat);
END $$;

-- =============================================================================================
-- Required functions
-- =============================================================================================

-- Seat map of a performance (table function): one row per seat of its hall.
CREATE FUNCTION seat_map(p_performance_id integer)
RETURNS TABLE (seat_label text, section text, category text, price numeric(10,2), status seat_status_t)
LANGUAGE plpgsql STABLE SET search_path = ticket, pg_temp AS $$
#variable_conflict use_column
BEGIN
    IF NOT EXISTS (SELECT 1 FROM performance WHERE performance_id = p_performance_id) THEN
        RAISE EXCEPTION 'performance % does not exist', p_performance_id USING ERRCODE = 'no_data_found';
    END IF;
    RETURN QUERY
    SELECT sc.code || '-' || s.row_label || s.seat_no, sc.name, tc.code, pl.price::numeric(10,2), ss.status
    FROM seat_status ss
    JOIN seat s             ON s.seat_id = ss.seat_id
    JOIN section sc         ON sc.section_id = s.section_id
    JOIN ticket_category tc ON tc.category_id = sc.category_id
    LEFT JOIN price_list pl ON pl.performance_id = ss.performance_id AND pl.category_id = sc.category_id
    WHERE ss.performance_id = p_performance_id
    ORDER BY tc.rank, sc.code, s.row_label, s.seat_no;
END $$;

-- Total of a booking computed from its lines, promo discount, service fee and VAT (BR9).
-- It does not read booking.total, so it can be compared with the stored value (query Q8).
CREATE FUNCTION booking_total(p_booking_id integer) RETURNS numeric(10,2)
LANGUAGE plpgsql STABLE SET search_path = ticket, pg_temp AS $$
DECLARE
    v_subtotal numeric(10,2);
    v_tickets  integer;
    v_pct      numeric(5,2);
    v_base     numeric(10,2);
BEGIN
    IF NOT EXISTS (SELECT 1 FROM booking WHERE booking_id = p_booking_id) THEN
        RAISE EXCEPTION 'booking % does not exist', p_booking_id USING ERRCODE = 'no_data_found';
    END IF;
    SELECT coalesce(sum(unit_price), 0), count(*) INTO v_subtotal, v_tickets
    FROM booking_line WHERE booking_id = p_booking_id;
    SELECT pc.discount_pct INTO v_pct
    FROM promo_redemption r JOIN promo_code pc ON pc.promo_code_id = r.promo_code_id
    WHERE r.booking_id = p_booking_id;
    v_base := v_subtotal - round(v_subtotal * coalesce(v_pct, 0) / 100, 2) + 10.00 * v_tickets;
    RETURN v_base + round(v_base * 0.20, 2);
END $$;

-- How many more times a promo code can be redeemed (never negative), counted over its rows (BR5).
CREATE FUNCTION promo_uses_left(p_promo_code_id integer) RETURNS integer
LANGUAGE plpgsql STABLE SET search_path = ticket, pg_temp AS $$
DECLARE
    v_max integer;
BEGIN
    SELECT max_redemptions INTO v_max FROM promo_code WHERE promo_code_id = p_promo_code_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'promo code % does not exist', p_promo_code_id USING ERRCODE = 'no_data_found';
    END IF;
    RETURN greatest(v_max - (SELECT count(*) FROM promo_redemption WHERE promo_code_id = p_promo_code_id), 0);
END $$;

-- =============================================================================================
-- Seat maps (event planner)
-- =============================================================================================

-- Creates the seat map of a new performance: one AVAILABLE seat_status row per seat of its hall
-- and one INIT history row each (BR6). seats_remaining is set by the seat_status trigger.
CREATE PROCEDURE create_seat_map(p_performance_id integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
DECLARE
    v_hall integer;
BEGIN
    SELECT hall_id INTO v_hall FROM performance WHERE performance_id = p_performance_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'performance % does not exist', p_performance_id USING ERRCODE = 'no_data_found';
    END IF;
    IF EXISTS (SELECT 1 FROM seat_status WHERE performance_id = p_performance_id) THEN
        RAISE EXCEPTION 'performance % already has a seat map', p_performance_id;
    END IF;
    INSERT INTO seat_status (performance_id, seat_id, status)
    SELECT p_performance_id, s.seat_id, 'AVAILABLE'
    FROM seat s JOIN section sc ON sc.section_id = s.section_id
    WHERE sc.hall_id = v_hall
    ORDER BY s.seat_id;
    INSERT INTO seat_status_history (performance_id, seat_id, action, old_status, new_status, changed_by)
    SELECT performance_id, seat_id, 'INIT', NULL, 'AVAILABLE', caller()
    FROM seat_status WHERE performance_id = p_performance_id
    ORDER BY seat_id;
END $$;

-- Blocks (p_block = true) or unblocks seats of a performance, e.g. for technical equipment.
CREATE PROCEDURE block_seats(p_performance_id integer, p_seat_ids integer[], p_block boolean DEFAULT true)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
DECLARE
    r record;
BEGIN
    IF p_seat_ids IS NULL OR cardinality(p_seat_ids) = 0 THEN
        RAISE EXCEPTION 'block_seats: no seats given for performance %', p_performance_id;
    END IF;
    IF (SELECT count(*) FROM seat_status
        WHERE performance_id = p_performance_id AND seat_id = ANY (p_seat_ids))
       <> (SELECT count(DISTINCT x) FROM unnest(p_seat_ids) x) THEN
        RAISE EXCEPTION 'block_seats: some of the seats % are not part of the seat map of performance %',
            p_seat_ids, p_performance_id;
    END IF;
    FOR r IN SELECT seat_id, status, booking_id FROM seat_status
             WHERE performance_id = p_performance_id AND seat_id = ANY (p_seat_ids)
             ORDER BY seat_id FOR UPDATE
    LOOP
        IF p_block AND r.status <> 'AVAILABLE' THEN
            RAISE EXCEPTION 'seat % of performance % is %, only an AVAILABLE seat can be blocked',
                seat_label(r.seat_id), p_performance_id, seat_state_text(r.status, r.booking_id);
        ELSIF NOT p_block AND r.status <> 'BLOCKED' THEN
            RAISE EXCEPTION 'seat % of performance % is %, only a BLOCKED seat can be unblocked',
                seat_label(r.seat_id), p_performance_id, seat_state_text(r.status, r.booking_id);
        END IF;
        INSERT INTO seat_status_history (performance_id, seat_id, action, old_status, new_status, changed_by)
        VALUES (p_performance_id, r.seat_id,
                CASE WHEN p_block THEN 'BLOCK' ELSE 'UNBLOCK' END::seat_action_t,
                r.status, CASE WHEN p_block THEN 'BLOCKED' ELSE 'AVAILABLE' END::seat_status_t, caller());
    END LOOP;
END $$;

CREATE PROCEDURE unblock_seats(p_performance_id integer, p_seat_ids integer[])
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
BEGIN
    CALL block_seats(p_performance_id, p_seat_ids, false);
END $$;

-- =============================================================================================
-- Bookings
-- =============================================================================================

-- Starts a booking (status HELD, hold starts now). For BOX_OFFICE the clerk is the calling staff
-- member; an administrator may name the clerk in p_clerk_id.
--   CALL ticket.create_booking(12, 130, 'BOX_OFFICE', NULL);      -- returns p_booking_id
CREATE PROCEDURE create_booking(p_customer_id integer, p_performance_id integer,
                                p_channel sales_channel_t, INOUT p_booking_id integer DEFAULT NULL,
                                p_clerk_id integer DEFAULT NULL)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
DECLARE
    v_start  timestamptz;
    v_venue  integer;
    v_clerk  integer;
    v_job    staff_job_t;
    v_cvenue integer;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM customer WHERE customer_id = p_customer_id) THEN
        RAISE EXCEPTION 'customer % does not exist', p_customer_id USING ERRCODE = 'no_data_found';
    END IF;
    SELECT p.starts_at, h.venue_id INTO v_start, v_venue
    FROM performance p JOIN hall h ON h.hall_id = p.hall_id WHERE p.performance_id = p_performance_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'performance % does not exist', p_performance_id USING ERRCODE = 'no_data_found';
    END IF;
    IF v_start <= now() THEN
        RAISE EXCEPTION 'performance % started at %, it can no longer be booked', p_performance_id, v_start;
    END IF;

    IF p_channel = 'BOX_OFFICE' THEN
        v_clerk := caller_staff_id();
        IF v_clerk IS NULL AND caller_is_admin() THEN
            v_clerk := p_clerk_id;                       -- administrator books for a named clerk
        END IF;
        IF v_clerk IS NULL THEN
            RAISE EXCEPTION 'a BOX_OFFICE booking needs a box-office clerk: database user % is not a staff member', caller();
        END IF;
        SELECT job, venue_id INTO v_job, v_cvenue FROM staff WHERE staff_id = v_clerk;
        IF v_job IS DISTINCT FROM 'BOX_OFFICE_CLERK' THEN
            RAISE EXCEPTION 'staff member % is %, not a box-office clerk', v_clerk, coalesce(v_job::text, 'unknown');
        END IF;
        IF v_cvenue <> v_venue THEN
            RAISE EXCEPTION 'clerk % works at venue %, but performance % is at venue %',
                v_clerk, v_cvenue, p_performance_id, v_venue;
        END IF;
    END IF;

    INSERT INTO booking (customer_id, performance_id, channel, clerk_id, status, held_at)
    VALUES (p_customer_id, p_performance_id, p_channel, v_clerk, 'HELD', now())
    RETURNING booking_id INTO p_booking_id;
END $$;

-- Adds seats to a HELD booking: every seat must be AVAILABLE; it becomes HELD by the booking
-- (a HOLD history row, trigger 1) and gets a booking line whose price trigger 3 takes from the
-- price list. All seats or none.
CREATE PROCEDURE hold_seats(p_booking_id integer, p_seat_ids integer[])
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
DECLARE
    b        booking%ROWTYPE;
    v_hall   integer;
    v_start  timestamptz;
    v_seat   integer;
    v_found  integer;
    v_shall  integer;
    v_status seat_status_t;
    v_holder integer;
    v_line   smallint;
BEGIN
    IF p_seat_ids IS NULL OR cardinality(p_seat_ids) = 0 THEN
        RAISE EXCEPTION 'hold_seats: no seats given for booking %', p_booking_id;
    END IF;
    SELECT * INTO b FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'booking % does not exist', p_booking_id USING ERRCODE = 'no_data_found';
    END IF;
    IF b.status <> 'HELD' THEN
        RAISE EXCEPTION 'booking % is %, seats can only be added to a HELD booking', p_booking_id, b.status;
    END IF;
    IF now() > b.held_at + interval '10 minutes' THEN
        RAISE EXCEPTION 'the hold of booking % started at % and is older than 10 minutes, it cannot get more seats',
            p_booking_id, b.held_at;
    END IF;
    SELECT hall_id, starts_at INTO v_hall, v_start FROM performance WHERE performance_id = b.performance_id;
    IF v_start <= now() THEN
        RAISE EXCEPTION 'performance % started at %, seats can no longer be held', b.performance_id, v_start;
    END IF;

    SELECT x INTO v_seat FROM unnest(p_seat_ids) x GROUP BY x HAVING count(*) > 1 LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'hold_seats: seat id % is listed more than once', v_seat;
    END IF;
    FOREACH v_seat IN ARRAY p_seat_ids LOOP
        SELECT s.seat_id, sc.hall_id INTO v_found, v_shall
        FROM seat s JOIN section sc ON sc.section_id = s.section_id WHERE s.seat_id = v_seat;
        IF v_found IS NULL THEN
            RAISE EXCEPTION 'seat id % does not exist', v_seat USING ERRCODE = 'no_data_found';
        ELSIF v_shall <> v_hall THEN
            RAISE EXCEPTION 'seat % is in hall %, but performance % is in hall %',
                seat_label(v_seat), v_shall, b.performance_id, v_hall;
        END IF;
    END LOOP;

    -- Lock all seat rows first, always in seat_id order: two sessions holding the same seats in a
    -- different order then wait for each other instead of deadlocking (experiment G2.3).
    PERFORM 1 FROM seat_status
    WHERE performance_id = b.performance_id AND seat_id = ANY (p_seat_ids)
    ORDER BY seat_id FOR UPDATE;

    SELECT coalesce(max(line_no), 0) INTO v_line FROM booking_line WHERE booking_id = p_booking_id;
    FOREACH v_seat IN ARRAY p_seat_ids LOOP              -- lines in the order the seats were given
        SELECT status, booking_id INTO v_status, v_holder
        FROM seat_status WHERE performance_id = b.performance_id AND seat_id = v_seat;
        IF v_status <> 'AVAILABLE' THEN
            RAISE EXCEPTION 'seat % of performance % is %, cannot hold it for booking %',
                seat_label(v_seat), b.performance_id, seat_state_text(v_status, v_holder), p_booking_id
                USING HINT = 'choose another seat; ticket.seat_map() shows the AVAILABLE seats';
        END IF;
        INSERT INTO seat_status_history (performance_id, seat_id, action, old_status, new_status, booking_id, changed_by)
        VALUES (b.performance_id, v_seat, 'HOLD', 'AVAILABLE', 'HELD', p_booking_id, caller());
        v_line := v_line + 1;
        INSERT INTO booking_line (booking_id, line_no, seat_id)           -- unit_price: trigger 3
        VALUES (p_booking_id, v_line, v_seat);
    END LOOP;
END $$;

-- Applies a promo code to a HELD booking. Validity period and maximum number of redemptions
-- are checked by the promo_redemption trigger (BR5), which also recomputes the booking total.
CREATE PROCEDURE apply_promo(p_booking_id integer, p_code text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
DECLARE
    v_status booking_status_t;
    v_promo  integer;
BEGIN
    SELECT status INTO v_status FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'booking % does not exist', p_booking_id USING ERRCODE = 'no_data_found';
    END IF;
    IF v_status <> 'HELD' THEN
        RAISE EXCEPTION 'booking % is %, a promo code can only be applied to a HELD booking', p_booking_id, v_status;
    END IF;
    SELECT promo_code_id INTO v_promo FROM promo_code WHERE code = upper(btrim(p_code));
    IF NOT FOUND THEN
        RAISE EXCEPTION 'promo code % does not exist', upper(btrim(p_code)) USING ERRCODE = 'no_data_found';
    END IF;
    IF EXISTS (SELECT 1 FROM promo_redemption WHERE booking_id = p_booking_id) THEN
        RAISE EXCEPTION 'booking % already uses a promo code, a booking can use at most one', p_booking_id
            USING ERRCODE = 'unique_violation';
    END IF;
    INSERT INTO promo_redemption (booking_id, promo_code_id, redeemed_at) VALUES (p_booking_id, v_promo, now());
END $$;

-- Confirms a booking (BR2): at least one line, hold not older than 10 minutes, every seat HELD
-- by this booking. All its seats become SOLD (SALE history rows), the booking CONFIRMED.
CREATE PROCEDURE confirm_booking(p_booking_id integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
DECLARE
    b       booking%ROWTYPE;
    v_lines integer;
    r       record;
BEGIN
    SELECT * INTO b FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'booking % does not exist', p_booking_id USING ERRCODE = 'no_data_found';
    END IF;
    IF b.status <> 'HELD' THEN
        RAISE EXCEPTION 'booking % is %, only a HELD booking can be confirmed', p_booking_id, b.status;
    END IF;
    SELECT count(*) INTO v_lines FROM booking_line WHERE booking_id = p_booking_id;
    IF v_lines = 0 THEN
        RAISE EXCEPTION 'booking % has no lines, cannot confirm it', p_booking_id;
    END IF;
    IF now() > b.held_at + interval '10 minutes' THEN
        RAISE EXCEPTION 'the hold of booking % is % minutes old (limit 10), cannot confirm it',
            p_booking_id, round(extract(epoch FROM now() - b.held_at)::numeric / 60, 1);
    END IF;

    FOR r IN SELECT ss.seat_id, ss.status, ss.booking_id
             FROM booking_line l
             JOIN seat_status ss ON ss.performance_id = b.performance_id AND ss.seat_id = l.seat_id
             WHERE l.booking_id = p_booking_id
             ORDER BY ss.seat_id
             FOR UPDATE OF ss
    LOOP
        IF r.status <> 'HELD' OR r.booking_id IS DISTINCT FROM p_booking_id THEN
            RAISE EXCEPTION 'seat % of performance % is %, not HELD by booking %, cannot confirm it',
                seat_label(r.seat_id), b.performance_id, seat_state_text(r.status, r.booking_id), p_booking_id;
        END IF;
        INSERT INTO seat_status_history (performance_id, seat_id, action, old_status, new_status, booking_id, changed_by)
        VALUES (b.performance_id, r.seat_id, 'SALE', 'HELD', 'SOLD', p_booking_id, caller());
    END LOOP;

    UPDATE booking SET status = 'CONFIRMED' WHERE booking_id = p_booking_id;   -- trigger 2 sets confirmed_at
END $$;

-- Cancels a HELD or CONFIRMED booking. The booking trigger releases its seats (BR3).
CREATE PROCEDURE cancel_booking(p_booking_id integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
DECLARE
    v_status booking_status_t;
BEGIN
    SELECT status INTO v_status FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'booking % does not exist', p_booking_id USING ERRCODE = 'no_data_found';
    END IF;
    IF v_status NOT IN ('HELD', 'CONFIRMED') THEN
        RAISE EXCEPTION 'booking % is %, only HELD or CONFIRMED bookings can be cancelled', p_booking_id, v_status;
    END IF;
    UPDATE booking SET status = 'CANCELLED' WHERE booking_id = p_booking_id;
END $$;

-- Turns every HELD booking whose hold is older than 10 minutes into EXPIRED (seats released by the
-- booking trigger). Each booking is handled in its own BEGIN ... EXCEPTION block, i.e. its own
-- savepoint: if one booking fails, only that booking's changes are rolled back, the error is
-- reported as a WARNING and the other bookings are still expired.
CREATE PROCEDURE expire_holds(INOUT p_expired integer DEFAULT 0)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
DECLARE
    v_id integer;
BEGIN
    p_expired := 0;
    FOR v_id IN SELECT booking_id FROM booking
                WHERE status = 'HELD' AND held_at < now() - interval '10 minutes'
                ORDER BY booking_id
                FOR UPDATE SKIP LOCKED                 -- a booking being confirmed right now is skipped
    LOOP
        BEGIN
            UPDATE booking SET status = 'EXPIRED' WHERE booking_id = v_id;
            p_expired := p_expired + 1;
        EXCEPTION WHEN OTHERS THEN
            RAISE WARNING 'expire_holds: booking % could not be expired (%), skipped', v_id, SQLERRM;
        END;
    END LOOP;
END $$;

-- Checks a ticket in at a gate (BR3): booking CONFIRMED or CHECKED_IN, each ticket at most once,
-- from 3 hours before the start until the end of the performance. Door staff can only check in
-- at their own venue. The first check-in turns the booking CHECKED_IN (check_in trigger).
CREATE PROCEDURE check_in_ticket(p_booking_id integer, p_line_no integer, p_gate text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
DECLARE
    b        booking%ROWTYPE;
    v_seat   integer;
    v_start  timestamptz;
    v_end    timestamptz;
    v_venue  integer;
    v_staff  integer;
    v_job    staff_job_t;
    v_svenue integer;
    v_prev   check_in%ROWTYPE;
BEGIN
    SELECT * INTO b FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'booking % does not exist', p_booking_id USING ERRCODE = 'no_data_found';
    END IF;
    SELECT seat_id INTO v_seat FROM booking_line WHERE booking_id = p_booking_id AND line_no = p_line_no;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'booking % has no line %', p_booking_id, p_line_no USING ERRCODE = 'no_data_found';
    END IF;
    IF b.status NOT IN ('CONFIRMED', 'CHECKED_IN') THEN
        RAISE EXCEPTION 'booking % is %, only CONFIRMED or CHECKED_IN bookings can be checked in', p_booking_id, b.status;
    END IF;
    SELECT * INTO v_prev FROM check_in WHERE booking_id = p_booking_id AND line_no = p_line_no;
    IF FOUND THEN
        RAISE EXCEPTION 'ticket %/% (seat %) was already checked in at % at gate %',
            p_booking_id, p_line_no, seat_label(v_seat), v_prev.checked_in_at, v_prev.gate
            USING ERRCODE = 'unique_violation';
    END IF;
    SELECT p.starts_at, p.ends_at, h.venue_id INTO v_start, v_end, v_venue
    FROM performance p JOIN hall h ON h.hall_id = p.hall_id WHERE p.performance_id = b.performance_id;
    IF now() < v_start - interval '3 hours' OR now() > v_end THEN
        RAISE EXCEPTION 'performance % runs from % to %, check-in is open from % until the end',
            b.performance_id, v_start, v_end, v_start - interval '3 hours';
    END IF;

    v_staff := caller_staff_id();
    IF v_staff IS NOT NULL THEN
        SELECT job, venue_id INTO v_job, v_svenue FROM staff WHERE staff_id = v_staff;
        IF v_job <> 'DOOR_STAFF' THEN
            RAISE EXCEPTION 'staff member % is %, only door staff check tickets in', v_staff, v_job;
        END IF;
        IF v_svenue IS DISTINCT FROM v_venue THEN
            RAISE EXCEPTION 'door staff member % works at venue %, but performance % is at venue %',
                v_staff, v_svenue, b.performance_id, v_venue USING ERRCODE = 'insufficient_privilege';
        END IF;
    ELSIF caller_is_admin() THEN
        -- an administrator checks in on behalf of the venue's door staff
        SELECT staff_id INTO v_staff FROM staff
        WHERE job = 'DOOR_STAFF' AND venue_id = v_venue ORDER BY staff_id LIMIT 1;
    END IF;
    IF v_staff IS NULL THEN
        RAISE EXCEPTION 'database user % is not a door staff member, cannot check tickets in', caller()
            USING ERRCODE = 'insufficient_privilege';
    END IF;

    INSERT INTO check_in (booking_id, line_no, gate, checked_in_at, staff_id)
    VALUES (p_booking_id, p_line_no, upper(btrim(p_gate)), now(), v_staff);
END $$;

-- Moves a CONFIRMED booking to another performance of the same event (BR7). new_seat_ids[i] is
-- the new seat of line i (lines in line_no order); it must be AVAILABLE and in the same ticket
-- category as the old seat. New seats become SOLD, old seats AVAILABLE, line prices do not change.
-- All or nothing: the moves run in a BEGIN ... EXCEPTION block (a savepoint). When any line fails,
-- PostgreSQL rolls back to the savepoint, undoing the lines already moved, and the handler raises
-- one error that says which booking, performance and line failed and that nothing was changed.
CREATE PROCEDURE move_booking(p_booking_id integer, p_new_performance_id integer, p_new_seat_ids integer[])
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
DECLARE
    b          booking%ROWTYPE;
    v_old_ev   integer;
    v_new_ev   integer;
    v_new_hall integer;
    v_start    timestamptz;
    v_lines    integer[];
    v_i        integer;
    v_old_seat integer;
    v_new_seat integer;
    v_old_cat  text;
    v_new_cat  text;
    v_shall    integer;
    v_status   seat_status_t;
    v_holder   integer;
    v_msg      text;
    v_state    text;
BEGIN
    SELECT * INTO b FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'booking % does not exist', p_booking_id USING ERRCODE = 'no_data_found';
    END IF;
    IF b.status <> 'CONFIRMED' THEN
        RAISE EXCEPTION 'booking % is %, only a CONFIRMED booking can be moved', p_booking_id, b.status;
    END IF;
    IF p_new_performance_id = b.performance_id THEN
        RAISE EXCEPTION 'booking % is already for performance %', p_booking_id, p_new_performance_id;
    END IF;
    SELECT event_id INTO v_old_ev FROM performance WHERE performance_id = b.performance_id;
    SELECT event_id, hall_id, starts_at INTO v_new_ev, v_new_hall, v_start
    FROM performance WHERE performance_id = p_new_performance_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'performance % does not exist', p_new_performance_id USING ERRCODE = 'no_data_found';
    END IF;
    IF v_new_ev <> v_old_ev THEN
        RAISE EXCEPTION 'performance % is of event %, but booking % is for event %; a booking can only move to a performance of the same event',
            p_new_performance_id, v_new_ev, p_booking_id, v_old_ev;
    END IF;
    IF v_start <= now() THEN
        RAISE EXCEPTION 'performance % started at %, a booking cannot be moved to it', p_new_performance_id, v_start;
    END IF;

    SELECT array_agg(line_no ORDER BY line_no) INTO v_lines FROM booking_line WHERE booking_id = p_booking_id;
    IF cardinality(p_new_seat_ids) IS DISTINCT FROM cardinality(v_lines) THEN
        RAISE EXCEPTION 'booking % has % lines, but % new seats were given',
            p_booking_id, cardinality(v_lines), coalesce(cardinality(p_new_seat_ids), 0);
    END IF;
    IF (SELECT count(DISTINCT x) FROM unnest(p_new_seat_ids) x) <> cardinality(p_new_seat_ids) THEN
        RAISE EXCEPTION 'move_booking: a new seat is listed more than once in %', p_new_seat_ids;
    END IF;

    -- lock the old and the new seat rows in one consistent order (performance_id, seat_id)
    PERFORM 1 FROM seat_status ss
    WHERE (ss.performance_id = b.performance_id
           AND ss.seat_id IN (SELECT seat_id FROM booking_line WHERE booking_id = p_booking_id))
       OR (ss.performance_id = p_new_performance_id AND ss.seat_id = ANY (p_new_seat_ids))
    ORDER BY ss.performance_id, ss.seat_id
    FOR UPDATE;

    BEGIN                                                  -- savepoint
        FOR v_i IN 1 .. cardinality(v_lines) LOOP
            SELECT seat_id INTO v_old_seat FROM booking_line WHERE booking_id = p_booking_id AND line_no = v_lines[v_i];
            v_new_seat := p_new_seat_ids[v_i];
            SELECT tc.code INTO v_old_cat FROM seat s JOIN section sc ON sc.section_id = s.section_id
                JOIN ticket_category tc ON tc.category_id = sc.category_id WHERE s.seat_id = v_old_seat;
            SELECT tc.code, sc.hall_id INTO v_new_cat, v_shall FROM seat s JOIN section sc ON sc.section_id = s.section_id
                JOIN ticket_category tc ON tc.category_id = sc.category_id WHERE s.seat_id = v_new_seat;
            IF v_shall IS NULL THEN
                RAISE EXCEPTION 'line %: seat id % does not exist', v_lines[v_i], v_new_seat;
            ELSIF v_shall <> v_new_hall THEN
                RAISE EXCEPTION 'line %: seat % is not in hall % of performance %',
                    v_lines[v_i], seat_label(v_new_seat), v_new_hall, p_new_performance_id;
            ELSIF v_new_cat <> v_old_cat THEN
                RAISE EXCEPTION 'line %: new seat % is %, but the old seat % is %; the ticket category must stay the same',
                    v_lines[v_i], seat_label(v_new_seat), v_new_cat, seat_label(v_old_seat), v_old_cat;
            END IF;
            SELECT status, booking_id INTO v_status, v_holder
            FROM seat_status WHERE performance_id = p_new_performance_id AND seat_id = v_new_seat;
            IF v_status <> 'AVAILABLE' THEN
                RAISE EXCEPTION 'line %: seat % of performance % is %, cannot move booking % there',
                    v_lines[v_i], seat_label(v_new_seat), p_new_performance_id,
                    seat_state_text(v_status, v_holder), p_booking_id;
            END IF;

            INSERT INTO seat_status_history (performance_id, seat_id, action, old_status, new_status, booking_id, changed_by)
            VALUES (b.performance_id,     v_old_seat, 'RELEASE', 'SOLD',      'AVAILABLE', p_booking_id, caller()),
                   (p_new_performance_id, v_new_seat, 'HOLD',    'AVAILABLE', 'HELD',      p_booking_id, caller()),
                   (p_new_performance_id, v_new_seat, 'SALE',    'HELD',      'SOLD',      p_booking_id, caller());
        END LOOP;

        UPDATE booking SET performance_id = p_new_performance_id WHERE booking_id = p_booking_id;
        UPDATE booking_line l
        SET seat_id = n.seat_id                            -- unit_price is not touched (BR7)
        FROM unnest(v_lines, p_new_seat_ids) AS n(line_no, seat_id)
        WHERE l.booking_id = p_booking_id AND l.line_no = n.line_no;
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT, v_state = RETURNED_SQLSTATE;
        RAISE EXCEPTION 'booking % was not moved to performance %: %; no seat was changed',
            p_booking_id, p_new_performance_id, v_msg USING ERRCODE = v_state;
    END;
END $$;

-- =============================================================================================
-- Money
-- =============================================================================================

-- Records a payment of a HELD, CONFIRMED or CHECKED_IN booking. The payment trigger rejects a
-- payment that would make the sum of payments larger than the total (BR9).
CREATE PROCEDURE record_payment(p_booking_id integer, p_method payment_method_t, p_amount numeric,
                                INOUT p_payment_id integer DEFAULT NULL)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
DECLARE
    v_status booking_status_t;
BEGIN
    SELECT status INTO v_status FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'booking % does not exist', p_booking_id USING ERRCODE = 'no_data_found';
    END IF;
    IF v_status NOT IN ('HELD', 'CONFIRMED', 'CHECKED_IN') THEN
        RAISE EXCEPTION 'booking % is %, it cannot be paid', p_booking_id, v_status;
    END IF;
    INSERT INTO payment (booking_id, method, amount, paid_at, received_by)
    VALUES (p_booking_id, p_method, p_amount, now(), caller_staff_id())
    RETURNING payment_id INTO p_payment_id;
END $$;

-- Records (part of) a refund of a CANCELLED booking. The refund trigger rejects a refund that
-- would make the refunds larger than the payments (BR8).
CREATE PROCEDURE record_refund(p_booking_id integer, p_amount numeric, p_reason text,
                               INOUT p_refund_id integer DEFAULT NULL)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ticket, pg_temp AS $$
BEGIN
    PERFORM 1 FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'booking % does not exist', p_booking_id USING ERRCODE = 'no_data_found';
    END IF;
    INSERT INTO refund (booking_id, amount, refunded_at, reason, processed_by)
    VALUES (p_booking_id, p_amount, now(), p_reason, caller_staff_id())
    RETURNING refund_id INTO p_refund_id;
END $$;
