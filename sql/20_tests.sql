-- 20_tests.sql — business-rule tests for Ladin Tickets.
--
-- For every business rule BR1-BR12 at least one test tries to break it and prints PASS when the
-- database rejects the change; positive tests check valid operations; G1 shows that a procedure
-- that fails in the middle leaves no partial change. Bonus features are tested at the end.
--
-- Run (as the build user, e.g. postgres):   psql -d ladin_tickets -f sql/20_tests.sql
-- pgAdmin: open in the Query Tool and press F5; PASS/FAIL lines are in the Messages tab and the
-- summary is the last result.
--
-- Everything runs in ONE transaction that is rolled back at the end: the database is unchanged.
-- The tests do not depend on today's date: they create their own test halls (venue 1 and 2),
-- performances starting 2 hours / 2-3 days after now(), promo codes and bookings. now() is the
-- start time of the transaction, so a hold made in the test is 0 minutes old when it is confirmed.
-- Each test is a DO block; a rejected change is caught by BEGIN ... EXCEPTION, which also rolls
-- the attempted change back (savepoint), so the next test starts from a clean state.

BEGIN;
SET LOCAL search_path = ticket;
SET LOCAL client_min_messages = notice;

-- ---------------------------------------------------------------------------------------------
-- Test helpers (temporary, disappear at the end of the session)
-- ---------------------------------------------------------------------------------------------
CREATE TEMP TABLE test_result (n serial, rule text, test text, result text, detail text);
CREATE TEMP TABLE fx (name text PRIMARY KEY, id integer NOT NULL);           -- ids of the fixtures

CREATE FUNCTION pg_temp.fx(p_name text) RETURNS integer LANGUAGE sql AS
$$ SELECT id FROM fx WHERE name = p_name $$;
CREATE FUNCTION pg_temp.set_fx(p_name text, p_id integer) RETURNS void LANGUAGE sql AS
$$ INSERT INTO fx VALUES (p_name, p_id) ON CONFLICT (name) DO UPDATE SET id = EXCLUDED.id $$;
CREATE FUNCTION pg_temp.ok(p_rule text, p_test text, p_detail text DEFAULT '') RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO test_result (rule, test, result, detail) VALUES (p_rule, p_test, 'PASS', p_detail);
    RAISE NOTICE 'PASS  %  %  -- %', rpad(p_rule, 5), p_test, p_detail;
END $$;
CREATE FUNCTION pg_temp.ko(p_rule text, p_test text, p_detail text DEFAULT '') RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO test_result (rule, test, result, detail) VALUES (p_rule, p_test, 'FAIL', p_detail);
    RAISE NOTICE 'FAIL  %  %  -- %', rpad(p_rule, 5), p_test, p_detail;
END $$;
-- seat id of a test seat: section code, row, number
CREATE FUNCTION pg_temp.seat(p_hall integer, p_code text, p_row text, p_no integer) RETURNS integer
LANGUAGE sql AS $$
    SELECT s.seat_id FROM ticket.seat s JOIN ticket.section sc ON sc.section_id = s.section_id
    WHERE sc.hall_id = p_hall AND sc.code = p_code AND s.row_label = p_row AND s.seat_no = p_no $$;

-- ---------------------------------------------------------------------------------------------
-- Fixtures
--   hall T1 (venue 1): section TPA = CAT1, 2 rows x 5 seats; section TBA = CAT2, 1 row x 5 seats
--   hall T2 (venue 2): section TPA = CAT1, 1 row x 5 seats
--   P1 event E1 in T1 at now()+2h      P2 event E1 in T1 at now()+2 days
--   P3 event E2 in T1 at now()+3 days  P5 event E1 in T2 at now()+2h
--   promo codes TESTONE (max 1, valid now), TESTOLD (expired), TESTMANY (max 100, valid now)
-- ---------------------------------------------------------------------------------------------
DO $$
DECLARE
    v_t1 integer; v_t2 integer; v_s integer; v_id integer;
    v_e1 integer := (SELECT min(event_id) FROM ticket.event WHERE kind = 'CONCERT');
    v_e2 integer := (SELECT min(event_id) FROM ticket.event WHERE kind = 'THEATRE');
    v_cat1 smallint := (SELECT category_id FROM ticket.ticket_category WHERE code = 'CAT1');
    v_cat2 smallint := (SELECT category_id FROM ticket.ticket_category WHERE code = 'CAT2');
BEGIN
    INSERT INTO ticket.hall (venue_id, name) VALUES (1, 'Test Hall T1') RETURNING hall_id INTO v_t1;
    INSERT INTO ticket.hall (venue_id, name) VALUES (2, 'Test Hall T2') RETURNING hall_id INTO v_t2;
    INSERT INTO ticket.section (hall_id, code, name, category_id) VALUES (v_t1, 'TPA', 'Test Stalls', v_cat1) RETURNING section_id INTO v_s;
    INSERT INTO ticket.seat (section_id, row_label, seat_no) SELECT v_s, r, n FROM unnest(ARRAY['A','B']) r, generate_series(1, 5) n;
    INSERT INTO ticket.section (hall_id, code, name, category_id) VALUES (v_t1, 'TBA', 'Test Balcony', v_cat2) RETURNING section_id INTO v_s;
    INSERT INTO ticket.seat (section_id, row_label, seat_no) SELECT v_s, 'A', n FROM generate_series(1, 5) n;
    INSERT INTO ticket.section (hall_id, code, name, category_id) VALUES (v_t2, 'TPA', 'Test Stalls', v_cat1) RETURNING section_id INTO v_s;
    INSERT INTO ticket.seat (section_id, row_label, seat_no) SELECT v_s, 'A', n FROM generate_series(1, 5) n;
    PERFORM pg_temp.set_fx('T1', v_t1); PERFORM pg_temp.set_fx('T2', v_t2);
    PERFORM pg_temp.set_fx('E1', v_e1); PERFORM pg_temp.set_fx('E2', v_e2);

    INSERT INTO ticket.performance (event_id, hall_id, starts_at, ends_at)
    VALUES (v_e1, v_t1, now() + interval '2 hours', now() + interval '4 hours') RETURNING performance_id INTO v_id;
    PERFORM pg_temp.set_fx('P1', v_id);
    INSERT INTO ticket.performance (event_id, hall_id, starts_at, ends_at)
    VALUES (v_e1, v_t1, now() + interval '2 days', now() + interval '2 days 2 hours') RETURNING performance_id INTO v_id;
    PERFORM pg_temp.set_fx('P2', v_id);
    INSERT INTO ticket.performance (event_id, hall_id, starts_at, ends_at)
    VALUES (v_e2, v_t1, now() + interval '3 days', now() + interval '3 days 2 hours') RETURNING performance_id INTO v_id;
    PERFORM pg_temp.set_fx('P3', v_id);
    INSERT INTO ticket.performance (event_id, hall_id, starts_at, ends_at)
    VALUES (v_e1, v_t2, now() + interval '2 hours', now() + interval '4 hours') RETURNING performance_id INTO v_id;
    PERFORM pg_temp.set_fx('P5', v_id);

    INSERT INTO ticket.price_list (performance_id, category_id, price)
    SELECT p, c, CASE c WHEN v_cat1 THEN 800.00 ELSE 500.00 END
    FROM unnest(ARRAY[pg_temp.fx('P1'), pg_temp.fx('P2'), pg_temp.fx('P3')]) p, unnest(ARRAY[v_cat1, v_cat2]) c;
    INSERT INTO ticket.price_list (performance_id, category_id, price) VALUES (pg_temp.fx('P5'), v_cat1, 800.00);
    CALL ticket.create_seat_map(pg_temp.fx('P1'));
    CALL ticket.create_seat_map(pg_temp.fx('P2'));
    CALL ticket.create_seat_map(pg_temp.fx('P3'));
    CALL ticket.create_seat_map(pg_temp.fx('P5'));

    INSERT INTO ticket.promo_code (code, discount_pct, valid_from, valid_to, max_redemptions)
    VALUES ('TESTONE', 10, now() - interval '1 day', now() + interval '1 day', 1) RETURNING promo_code_id INTO v_id;
    PERFORM pg_temp.set_fx('PROMO_ONE', v_id);
    INSERT INTO ticket.promo_code (code, discount_pct, valid_from, valid_to, max_redemptions)
    VALUES ('TESTOLD', 10, now() - interval '60 days', now() - interval '30 days', 50) RETURNING promo_code_id INTO v_id;
    PERFORM pg_temp.set_fx('PROMO_OLD', v_id);
    INSERT INTO ticket.promo_code (code, discount_pct, valid_from, valid_to, max_redemptions)
    VALUES ('TESTMANY', 5, now() - interval '1 day', now() + interval '1 day', 100) RETURNING promo_code_id INTO v_id;
    PERFORM pg_temp.set_fx('PROMO_MANY', v_id);
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('SETUP', 'fixtures', 'unexpected error: ' || SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- V1 (positive): a complete booking — create, hold 2 seats, promo code, confirm, pay, check in
-- ---------------------------------------------------------------------------------------------
DO $$
DECLARE
    v_b integer; v_pay integer;
    v_p integer := pg_temp.fx('P1'); v_t integer := pg_temp.fx('T1');
    v_cap integer; v_rem integer; v_status text; v_total numeric; v_paid numeric;
BEGIN
    CALL ticket.create_booking(1, v_p, 'ONLINE', v_b);
    CALL ticket.hold_seats(v_b, ARRAY[pg_temp.seat(v_t, 'TPA', 'A', 1), pg_temp.seat(v_t, 'TPA', 'A', 2)]);
    CALL ticket.apply_promo(v_b, 'testone');                            -- codes are case-insensitive
    CALL ticket.confirm_booking(v_b);
    SELECT total INTO v_total FROM ticket.booking WHERE booking_id = v_b;
    CALL ticket.record_payment(v_b, 'CARD', v_total, v_pay);
    SET LOCAL ROLE demo_door;                                           -- door staff of venue 1
    CALL ticket.check_in_ticket(v_b, 1, 'a');
    RESET ROLE;
    PERFORM pg_temp.set_fx('B1', v_b);

    SELECT status, total INTO v_status, v_total FROM ticket.booking WHERE booking_id = v_b;
    SELECT sum(amount) INTO v_paid FROM ticket.payment WHERE booking_id = v_b;
    SELECT count(*), max(p.seats_remaining) INTO v_cap, v_rem
    FROM ticket.seat_status ss JOIN ticket.performance p USING (performance_id) WHERE ss.performance_id = v_p;
    -- 2 x 800.00 = 1600.00; -10 % = 1440.00; + 2 x 10.00 fee = 1460.00; + 20 % VAT = 1752.00
    IF v_status = 'CHECKED_IN' AND v_total = 1752.00 AND v_paid = v_total AND v_rem = v_cap - 2 THEN
        PERFORM pg_temp.ok('V1', 'complete booking flow', format('booking %s CHECKED_IN, total %s paid, %s of %s seats left', v_b, v_total, v_rem, v_cap));
    ELSE
        PERFORM pg_temp.ko('V1', 'complete booking flow', format('status %s total %s paid %s remaining %s/%s', v_status, v_total, v_paid, v_rem, v_cap));
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('V1', 'complete booking flow', SQLERRM);
END $$;

-- V2 (positive): a box-office clerk sells through the procedures (clerk = staff member of demo_clerk)
DO $$
DECLARE
    v_b integer; v_clerk integer;
    v_p integer := pg_temp.fx('P1');                                      -- read before SET ROLE:
    v_s integer := pg_temp.seat(pg_temp.fx('T1'), 'TBA', 'A', 1);       -- the test tables are postgres's
BEGIN
    SET LOCAL ROLE demo_clerk;
    CALL ticket.create_booking(2, v_p, 'BOX_OFFICE', v_b);
    CALL ticket.hold_seats(v_b, ARRAY[v_s]);
    CALL ticket.confirm_booking(v_b);
    RESET ROLE;
    SELECT clerk_id INTO v_clerk FROM ticket.booking WHERE booking_id = v_b;
    IF v_clerk = (SELECT staff_id FROM ticket.staff WHERE login_name = 'demo_clerk') THEN
        PERFORM pg_temp.ok('V2', 'box-office sale by demo_clerk', format('booking %s, clerk %s', v_b, v_clerk));
    ELSE
        PERFORM pg_temp.ko('V2', 'box-office sale by demo_clerk', format('clerk %s', v_clerk));
    END IF;
    PERFORM pg_temp.set_fx('B_CLERK', v_b);
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('V2', 'box-office sale by demo_clerk', SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- BR1: one current status per seat; never held/sold twice; seats_remaining never negative
-- ---------------------------------------------------------------------------------------------
DO $$
DECLARE v_b integer;
BEGIN
    CALL ticket.create_booking(3, pg_temp.fx('P1'), 'ONLINE', v_b);
    PERFORM pg_temp.set_fx('B2', v_b);
    BEGIN
        CALL ticket.hold_seats(v_b, ARRAY[pg_temp.seat(pg_temp.fx('T1'), 'TPA', 'A', 1)]);   -- SOLD to B1
        PERFORM pg_temp.ko('BR1', 'hold a seat that is already SOLD', 'accepted');
    EXCEPTION WHEN OTHERS THEN
        PERFORM pg_temp.ok('BR1', 'hold a seat that is already SOLD', SQLERRM);
    END;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR1', 'hold a seat that is already SOLD', 'unexpected error: ' || SQLERRM);
END $$;

DO $$
BEGIN
    UPDATE ticket.performance SET seats_remaining = -1 WHERE performance_id = pg_temp.fx('P1');
    PERFORM pg_temp.ko('BR1', 'seats_remaining below zero', 'accepted');
EXCEPTION WHEN check_violation THEN
    PERFORM pg_temp.ok('BR1', 'seats_remaining below zero', SQLERRM);
END $$;

DO $$
BEGIN
    INSERT INTO ticket.seat_status (performance_id, seat_id)
    VALUES (pg_temp.fx('P1'), pg_temp.seat(pg_temp.fx('T1'), 'TPA', 'A', 1));
    PERFORM pg_temp.ko('BR1', 'second status row for one seat', 'accepted');
EXCEPTION WHEN unique_violation THEN
    PERFORM pg_temp.ok('BR1', 'second status row for one seat', SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- BR2: confirm only with >= 1 line, hold <= 10 minutes old, every seat HELD by this booking
-- ---------------------------------------------------------------------------------------------
DO $$
BEGIN
    CALL ticket.confirm_booking(pg_temp.fx('B2'));                     -- B2 has no lines
    PERFORM pg_temp.ko('BR2', 'confirm a booking without lines', 'accepted');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR2', 'confirm a booking without lines', SQLERRM);
END $$;

DO $$
DECLARE v_b integer;
BEGIN
    CALL ticket.create_booking(4, pg_temp.fx('P1'), 'ONLINE', v_b);
    CALL ticket.hold_seats(v_b, ARRAY[pg_temp.seat(pg_temp.fx('T1'), 'TPA', 'B', 1)]);
    UPDATE ticket.booking SET held_at = now() - interval '11 minutes' WHERE booking_id = v_b;
    PERFORM pg_temp.set_fx('B3', v_b);
    BEGIN
        CALL ticket.confirm_booking(v_b);
        PERFORM pg_temp.ko('BR2', 'confirm a hold older than 10 minutes', 'accepted');
    EXCEPTION WHEN OTHERS THEN
        PERFORM pg_temp.ok('BR2', 'confirm a hold older than 10 minutes', SQLERRM);
    END;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR2', 'confirm a hold older than 10 minutes', 'unexpected error: ' || SQLERRM);
END $$;

DO $$
DECLARE v_b integer; v_s integer := pg_temp.seat(pg_temp.fx('T1'), 'TPA', 'B', 2);
BEGIN
    CALL ticket.create_booking(5, pg_temp.fx('P1'), 'ONLINE', v_b);
    CALL ticket.hold_seats(v_b, ARRAY[v_s]);
    -- the seat is released behind the booking's back (e.g. by staff), then the booking tries to confirm
    INSERT INTO ticket.seat_status_history (performance_id, seat_id, action, old_status, new_status, booking_id)
    VALUES (pg_temp.fx('P1'), v_s, 'RELEASE', 'HELD', 'AVAILABLE', v_b);
    BEGIN
        CALL ticket.confirm_booking(v_b);
        PERFORM pg_temp.ko('BR2', 'confirm when a seat is no longer HELD by the booking', 'accepted');
    EXCEPTION WHEN OTHERS THEN
        PERFORM pg_temp.ok('BR2', 'confirm when a seat is no longer HELD by the booking', SQLERRM);
    END;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR2', 'confirm when a seat is no longer HELD by the booking', 'unexpected error: ' || SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- BR3: status flow; EXPIRED only from HELD, CANCELLED from HELD/CONFIRMED (both release seats);
--      check-in at most once and only for CONFIRMED/CHECKED_IN; first check-in -> CHECKED_IN
-- ---------------------------------------------------------------------------------------------
DO $$
BEGIN
    UPDATE ticket.booking SET status = 'HELD' WHERE booking_id = pg_temp.fx('B1');   -- CHECKED_IN -> HELD
    PERFORM pg_temp.ko('BR3', 'status CHECKED_IN -> HELD', 'accepted');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR3', 'status CHECKED_IN -> HELD', SQLERRM);
END $$;

DO $$
BEGIN
    UPDATE ticket.booking SET status = 'EXPIRED' WHERE booking_id = pg_temp.fx('B_CLERK');   -- CONFIRMED -> EXPIRED
    PERFORM pg_temp.ko('BR3', 'status CONFIRMED -> EXPIRED', CASE WHEN FOUND THEN 'accepted' ELSE 'test booking missing' END);
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR3', 'status CONFIRMED -> EXPIRED', SQLERRM);
END $$;

DO $$
BEGIN
    CALL ticket.check_in_ticket(pg_temp.fx('B1'), 1, 'B');                -- line 1 was checked in in V1
    PERFORM pg_temp.ko('BR3', 'check the same ticket in twice', 'accepted');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR3', 'check the same ticket in twice', SQLERRM);
END $$;

DO $$
BEGIN
    INSERT INTO ticket.check_in (booking_id, line_no, gate, staff_id)        -- direct insert, no procedure
    VALUES (pg_temp.fx('B3'), 1, 'A', (SELECT staff_id FROM ticket.staff WHERE login_name = 'demo_door'));
    PERFORM pg_temp.ko('BR3', 'check in a ticket of a HELD booking', 'accepted');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR3', 'check in a ticket of a HELD booking', SQLERRM);
END $$;

DO $$
DECLARE
    v_b integer := pg_temp.fx('B_CLERK'); v_p integer := pg_temp.fx('P1');
    v_before integer; v_after integer; v_held integer;
BEGIN
    SELECT seats_remaining INTO v_before FROM ticket.performance WHERE performance_id = v_p;
    CALL ticket.cancel_booking(v_b);
    SELECT seats_remaining INTO v_after FROM ticket.performance WHERE performance_id = v_p;
    SELECT count(*) INTO v_held FROM ticket.seat_status WHERE booking_id = v_b;
    IF v_after = v_before + 1 AND v_held = 0 THEN
        PERFORM pg_temp.ok('BR3', 'cancel releases the seats (positive)', format('seats_remaining %s -> %s', v_before, v_after));
    ELSE
        PERFORM pg_temp.ko('BR3', 'cancel releases the seats (positive)', format('%s -> %s, still held %s', v_before, v_after, v_held));
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR3', 'cancel releases the seats (positive)', 'unexpected error: ' || SQLERRM);
END $$;

DO $$
DECLARE v_n integer;
BEGIN
    UPDATE ticket.booking SET held_at = now() - interval '20 minutes' WHERE booking_id = pg_temp.fx('B2');
    CALL ticket.expire_holds(v_n);
    IF (SELECT status FROM ticket.booking WHERE booking_id = pg_temp.fx('B2')) = 'EXPIRED'
       AND (SELECT status FROM ticket.booking WHERE booking_id = pg_temp.fx('B3')) = 'EXPIRED'
       AND NOT EXISTS (SELECT 1 FROM ticket.seat_status WHERE booking_id = pg_temp.fx('B3')) THEN
        PERFORM pg_temp.ok('BR3', 'expire_holds expires old holds and frees their seats (positive)', format('%s bookings expired', v_n));
    ELSE
        PERFORM pg_temp.ko('BR3', 'expire_holds expires old holds and frees their seats (positive)', format('%s expired', v_n));
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR3', 'expire_holds expires old holds and frees their seats (positive)', 'unexpected error: ' || SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- BR4: a line keeps its price; changing the price list later never changes existing bookings
-- ---------------------------------------------------------------------------------------------
DO $$
DECLARE
    v_b integer := pg_temp.fx('B1');
    v_price_before numeric; v_price_after numeric; v_total_before numeric; v_total_after numeric;
BEGIN
    SELECT unit_price INTO v_price_before FROM ticket.booking_line WHERE booking_id = v_b AND line_no = 1;
    SELECT total INTO v_total_before FROM ticket.booking WHERE booking_id = v_b;
    UPDATE ticket.price_list SET price = price + 250
    WHERE performance_id = pg_temp.fx('P1') AND category_id = (SELECT category_id FROM ticket.ticket_category WHERE code = 'CAT1');
    SELECT unit_price INTO v_price_after FROM ticket.booking_line WHERE booking_id = v_b AND line_no = 1;
    SELECT total INTO v_total_after FROM ticket.booking WHERE booking_id = v_b;
    IF v_price_after = v_price_before AND v_total_after = v_total_before THEN
        PERFORM pg_temp.ok('BR4', 'price-list change does not change a sold ticket', format('line price stays %s after the list price became %s', v_price_after, v_price_before + 250));
    ELSE
        PERFORM pg_temp.ko('BR4', 'price-list change does not change a sold ticket', format('%s -> %s', v_price_before, v_price_after));
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR4', 'price-list change does not change a sold ticket', 'unexpected error: ' || SQLERRM);
END $$;

DO $$
DECLARE v_b integer; v_price numeric;
BEGIN
    CALL ticket.create_booking(6, pg_temp.fx('P1'), 'ONLINE', v_b);
    CALL ticket.hold_seats(v_b, ARRAY[pg_temp.seat(pg_temp.fx('T1'), 'TPA', 'B', 3)]);
    SELECT unit_price INTO v_price FROM ticket.booking_line WHERE booking_id = v_b;
    IF v_price = 1050.00 THEN                                            -- 800 + 250 from the test above
        PERFORM pg_temp.ok('BR4', 'new line gets the current list price (positive)', format('unit_price %s', v_price));
    ELSE
        PERFORM pg_temp.ko('BR4', 'new line gets the current list price (positive)', format('unit_price %s', v_price));
    END IF;
    PERFORM pg_temp.set_fx('B6', v_b);
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR4', 'new line gets the current list price (positive)', 'unexpected error: ' || SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- BR5: promo code only within validity, at most max_redemptions in total, one per booking
-- ---------------------------------------------------------------------------------------------
DO $$
BEGIN
    CALL ticket.apply_promo(pg_temp.fx('B6'), 'TESTOLD');
    PERFORM pg_temp.ko('BR5', 'redeem an expired promo code', 'accepted');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR5', 'redeem an expired promo code', SQLERRM);
END $$;

DO $$
BEGIN
    CALL ticket.apply_promo(pg_temp.fx('B6'), 'TESTONE');                -- its only redemption is used by B1
    PERFORM pg_temp.ko('BR5', 'redeem a code beyond max_redemptions', 'accepted');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR5', 'redeem a code beyond max_redemptions', SQLERRM);
END $$;

DO $$
BEGIN
    CALL ticket.apply_promo(pg_temp.fx('B6'), 'TESTMANY');               -- first code: fine (99 uses left)
    INSERT INTO ticket.promo_redemption (booking_id, promo_code_id)       -- a second redemption, directly
    VALUES (pg_temp.fx('B6'), pg_temp.fx('PROMO_MANY'));
    PERFORM pg_temp.ko('BR5', 'a second promo code for one booking', 'accepted');
EXCEPTION WHEN unique_violation THEN
    PERFORM pg_temp.ok('BR5', 'a second promo code for one booking', SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- BR6: every change is a history row that matches the seat's current status; the history is
--      append-only; current status and seats_remaining always follow from the history
-- ---------------------------------------------------------------------------------------------
DO $$
BEGIN
    INSERT INTO ticket.seat_status_history (performance_id, seat_id, action, old_status, new_status, booking_id)
    VALUES (pg_temp.fx('P1'), pg_temp.seat(pg_temp.fx('T1'), 'TPA', 'B', 5), 'SALE', 'HELD', 'SOLD', pg_temp.fx('B1'));
    PERFORM pg_temp.ko('BR6', 'history row that does not match the current status', 'accepted');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR6', 'history row that does not match the current status', SQLERRM);
END $$;

DO $$
BEGIN
    UPDATE ticket.seat_status_history SET new_status = 'AVAILABLE'
    WHERE history_id = (SELECT max(history_id) FROM ticket.seat_status_history);
    PERFORM pg_temp.ko('BR6', 'rewrite a history row', 'accepted');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR6', 'rewrite a history row', SQLERRM);
END $$;

DO $$
DECLARE v_wrong integer;
BEGIN
    SELECT count(*) INTO v_wrong
    FROM ticket.seat_status ss
    JOIN (SELECT DISTINCT ON (performance_id, seat_id) performance_id, seat_id, new_status
          FROM ticket.seat_status_history
          WHERE performance_id IN (pg_temp.fx('P1'), pg_temp.fx('P2'), pg_temp.fx('P3'))
          ORDER BY performance_id, seat_id, history_id DESC) h USING (performance_id, seat_id)
    WHERE ss.status <> h.new_status;
    v_wrong := v_wrong + (SELECT count(*) FROM ticket.performance p
                          WHERE p.performance_id IN (pg_temp.fx('P1'), pg_temp.fx('P2'), pg_temp.fx('P3'))
                            AND p.seats_remaining <> (SELECT count(*) FROM ticket.seat_status ss
                                                      WHERE ss.performance_id = p.performance_id AND ss.status = 'AVAILABLE'));
    IF v_wrong = 0 THEN
        PERFORM pg_temp.ok('BR6', 'seat map and seats_remaining follow the history (after all tests so far)', '0 differences');
    ELSE
        PERFORM pg_temp.ko('BR6', 'seat map and seats_remaining follow the history', v_wrong || ' differences');
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR6', 'seat map and seats_remaining follow the history (after all tests so far)', 'unexpected error: ' || SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- BR7: move a CONFIRMED booking to another performance of the same event, same category per
--      line, all or nothing, prices unchanged.  B7 on P1: line 1 CAT1 (TPA-A3), line 2 CAT2 (TBA-A2)
-- ---------------------------------------------------------------------------------------------
DO $$
DECLARE v_b integer; v_t integer := pg_temp.fx('T1');
BEGIN
    CALL ticket.create_booking(7, pg_temp.fx('P1'), 'ONLINE', v_b);
    CALL ticket.hold_seats(v_b, ARRAY[pg_temp.seat(v_t, 'TPA', 'A', 3), pg_temp.seat(v_t, 'TBA', 'A', 2)]);
    CALL ticket.confirm_booking(v_b);
    PERFORM pg_temp.set_fx('B7', v_b);
    -- B8 buys TBA-A5 of P2, so that seat is SOLD there
    CALL ticket.create_booking(8, pg_temp.fx('P2'), 'ONLINE', v_b);
    CALL ticket.hold_seats(v_b, ARRAY[pg_temp.seat(v_t, 'TBA', 'A', 5)]);
    CALL ticket.confirm_booking(v_b);
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('SETUP', 'fixtures', 'unexpected error: ' || SQLERRM);
END $$;

DO $$
DECLARE v_t integer := pg_temp.fx('T1');
BEGIN
    CALL ticket.move_booking(pg_temp.fx('B7'), pg_temp.fx('P3'),                -- P3 is another event
                             ARRAY[pg_temp.seat(v_t, 'TPA', 'A', 3), pg_temp.seat(v_t, 'TBA', 'A', 2)]);
    PERFORM pg_temp.ko('BR7', 'move to a performance of another event', 'accepted');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR7', 'move to a performance of another event', SQLERRM);
END $$;

DO $$
DECLARE v_t integer := pg_temp.fx('T1');
BEGIN
    CALL ticket.move_booking(pg_temp.fx('B7'), pg_temp.fx('P2'),                -- line 2: CAT1 seat for a CAT2 ticket
                             ARRAY[pg_temp.seat(v_t, 'TPA', 'A', 4), pg_temp.seat(v_t, 'TPA', 'A', 5)]);
    PERFORM pg_temp.ko('BR7', 'move with a seat of another category', 'accepted');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR7', 'move with a seat of another category', SQLERRM);
END $$;

DO $$
DECLARE v_t integer := pg_temp.fx('T1');
BEGIN
    CALL ticket.move_booking(pg_temp.fx('B7'), pg_temp.fx('P2'),                -- TBA-A5 is SOLD to B8 on P2
                             ARRAY[pg_temp.seat(v_t, 'TPA', 'A', 4), pg_temp.seat(v_t, 'TBA', 'A', 5)]);
    PERFORM pg_temp.ko('BR7', 'move to a seat that is SOLD', 'accepted');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR7', 'move to a seat that is SOLD', SQLERRM);
END $$;

-- G1: the failed moves above changed nothing (line 1 was already processed before line 2 failed)
DO $$
DECLARE
    v_b integer := pg_temp.fx('B7'); v_t integer := pg_temp.fx('T1');
    v_perf integer; v_old_sold integer; v_new_free integer;
BEGIN
    SELECT performance_id INTO v_perf FROM ticket.booking WHERE booking_id = v_b;
    SELECT count(*) INTO v_old_sold FROM ticket.seat_status
    WHERE performance_id = pg_temp.fx('P1') AND booking_id = v_b AND status = 'SOLD';
    SELECT count(*) INTO v_new_free FROM ticket.seat_status
    WHERE performance_id = pg_temp.fx('P2') AND status = 'AVAILABLE'
      AND seat_id IN (pg_temp.seat(v_t, 'TPA', 'A', 4), pg_temp.seat(v_t, 'TPA', 'A', 5));
    IF v_perf = pg_temp.fx('P1') AND v_old_sold = 2 AND v_new_free = 2 THEN
        PERFORM pg_temp.ok('G1', 'move_booking failing at line 2 leaves no partial change', 'booking still on P1, both old seats SOLD, new seats AVAILABLE');
    ELSE
        PERFORM pg_temp.ko('G1', 'move_booking failing at line 2 leaves no partial change', format('perf %s, old sold %s, new free %s', v_perf, v_old_sold, v_new_free));
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('G1', 'move_booking failing at line 2 leaves no partial change', 'unexpected error: ' || SQLERRM);
END $$;

DO $$
DECLARE
    v_b integer := pg_temp.fx('B7'); v_t integer := pg_temp.fx('T1');
    v_total_before numeric; v_total_after numeric; v_sold_new integer; v_free_old integer;
BEGIN
    SELECT total INTO v_total_before FROM ticket.booking WHERE booking_id = v_b;
    CALL ticket.move_booking(v_b, pg_temp.fx('P2'), ARRAY[pg_temp.seat(v_t, 'TPA', 'A', 4), pg_temp.seat(v_t, 'TBA', 'A', 3)]);
    SELECT total INTO v_total_after FROM ticket.booking WHERE booking_id = v_b;
    SELECT count(*) INTO v_sold_new FROM ticket.seat_status WHERE performance_id = pg_temp.fx('P2') AND booking_id = v_b AND status = 'SOLD';
    SELECT count(*) INTO v_free_old FROM ticket.seat_status
    WHERE performance_id = pg_temp.fx('P1') AND status = 'AVAILABLE'
      AND seat_id IN (pg_temp.seat(v_t, 'TPA', 'A', 3), pg_temp.seat(v_t, 'TBA', 'A', 2));
    IF v_sold_new = 2 AND v_free_old = 2 AND v_total_after = v_total_before THEN
        PERFORM pg_temp.ok('BR7', 'valid move (positive)', format('2 seats SOLD on P2, 2 freed on P1, total stays %s', v_total_after));
    ELSE
        PERFORM pg_temp.ko('BR7', 'valid move (positive)', format('sold %s freed %s total %s -> %s', v_sold_new, v_free_old, v_total_before, v_total_after));
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR7', 'valid move (positive)', SQLERRM);
END $$;

-- G1: hold_seats fails at its third seat -> the first two seats are not held either
DO $$
DECLARE v_b integer; v_t integer := pg_temp.fx('T1'); v_lines integer; v_held integer;
BEGIN
    CALL ticket.create_booking(9, pg_temp.fx('P1'), 'ONLINE', v_b);
    BEGIN
        CALL ticket.hold_seats(v_b, ARRAY[pg_temp.seat(v_t, 'TPA', 'B', 4), pg_temp.seat(v_t, 'TPA', 'B', 5),
                                          pg_temp.seat(v_t, 'TPA', 'A', 1)]);          -- A1 is SOLD to B1
        PERFORM pg_temp.ko('G1', 'hold_seats failing at seat 3 leaves no partial change', 'accepted');
        RETURN;
    EXCEPTION WHEN OTHERS THEN
        NULL;
    END;
    SELECT count(*) INTO v_lines FROM ticket.booking_line WHERE booking_id = v_b;
    SELECT count(*) INTO v_held FROM ticket.seat_status WHERE booking_id = v_b;
    IF v_lines = 0 AND v_held = 0 THEN
        PERFORM pg_temp.ok('G1', 'hold_seats failing at seat 3 leaves no partial change', 'no line, no held seat');
    ELSE
        PERFORM pg_temp.ko('G1', 'hold_seats failing at seat 3 leaves no partial change', format('%s lines, %s held', v_lines, v_held));
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('G1', 'hold_seats failing at seat 3 leaves no partial change', 'unexpected error: ' || SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- BR8: refunds in several parts, never more than paid
-- ---------------------------------------------------------------------------------------------
DO $$
DECLARE v_b integer; v_id integer;
BEGIN
    CALL ticket.create_booking(10, pg_temp.fx('P1'), 'ONLINE', v_b);
    CALL ticket.hold_seats(v_b, ARRAY[pg_temp.seat(pg_temp.fx('T1'), 'TBA', 'A', 4)]);
    CALL ticket.confirm_booking(v_b);
    CALL ticket.record_payment(v_b, 'CARD', 100.00, v_id);                -- partly paid
    v_id := NULL;
    BEGIN
        CALL ticket.record_refund(v_b, 50.00, 'test', v_id);              -- not cancelled yet
        PERFORM pg_temp.ko('BR8', 'refund a booking that is not cancelled', 'accepted');
    EXCEPTION WHEN OTHERS THEN
        PERFORM pg_temp.ok('BR8', 'refund a booking that is not cancelled', SQLERRM);
    END;
    CALL ticket.cancel_booking(v_b);
    v_id := NULL;
    CALL ticket.record_refund(v_b, 60.00, 'customer request, part 1', v_id);
    v_id := NULL;
    BEGIN
        CALL ticket.record_refund(v_b, 50.00, 'customer request, part 2', v_id);   -- 110 > 100 paid
        PERFORM pg_temp.ko('BR8', 'refunds larger than the payments', 'accepted');
    EXCEPTION WHEN OTHERS THEN
        PERFORM pg_temp.ok('BR8', 'refunds larger than the payments', SQLERRM);
    END;
    v_id := NULL;
    CALL ticket.record_refund(v_b, 40.00, 'customer request, part 2', v_id);       -- 100 = 100 paid
    PERFORM pg_temp.ok('BR8', 'refund in two parts up to the amount paid (positive)', '60.00 + 40.00 of 100.00');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR8', 'refund in parts', SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- BR9: total = (lines - discount + 10.00 per ticket) + 20 % VAT; payments never exceed the total
-- ---------------------------------------------------------------------------------------------
DO $$
DECLARE v_id integer;
BEGIN
    CALL ticket.record_payment(pg_temp.fx('B1'), 'CASH', 1.00, v_id);       -- B1 is fully paid
    PERFORM pg_temp.ko('BR9', 'pay more than the total', 'accepted');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ok('BR9', 'pay more than the total', SQLERRM);
END $$;

DO $$
BEGIN
    UPDATE ticket.booking SET total = total + 1 WHERE booking_id = pg_temp.fx('B1');
    PERFORM pg_temp.ko('BR9', 'stored total that does not follow the formula', 'accepted');
EXCEPTION WHEN check_violation THEN
    PERFORM pg_temp.ok('BR9', 'stored total that does not follow the formula', SQLERRM);
END $$;

DO $$
DECLARE v_wrong integer;
BEGIN
    SELECT count(*) INTO v_wrong FROM ticket.booking WHERE total <> ticket.booking_total(booking_id);
    IF v_wrong = 0 THEN
        PERFORM pg_temp.ok('BR9', 'booking_total() = stored total for every booking (positive)', (SELECT count(*) FROM ticket.booking) || ' bookings');
    ELSE
        PERFORM pg_temp.ko('BR9', 'booking_total() = stored total for every booking', v_wrong || ' differ');
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR9', 'booking_total() = stored total for every booking (positive)', 'unexpected error: ' || SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- BR10: referenced venue, hall, seat, event, customer, promo code cannot be deleted; a performance
--       with bookings cannot be deleted; without bookings it is deleted with its dependants
-- ---------------------------------------------------------------------------------------------
DO $$
DECLARE
    v_sql text;
    v_tests text[][] := ARRAY[
        ['delete a venue that has halls',          'DELETE FROM ticket.venue WHERE venue_id = 1'],
        ['delete a hall that has sections',          format('DELETE FROM ticket.hall WHERE hall_id = %s', pg_temp.fx('T1'))],
        ['delete a seat that was sold',            format('DELETE FROM ticket.seat WHERE seat_id = %s', pg_temp.seat(pg_temp.fx('T1'), 'TPA', 'A', 1))],
        ['delete an event with performances',      format('DELETE FROM ticket.event WHERE event_id = %s', pg_temp.fx('E1'))],
        ['delete a customer with bookings',        'DELETE FROM ticket.customer WHERE customer_id = 1'],
        ['delete a promo code that was redeemed',  format('DELETE FROM ticket.promo_code WHERE promo_code_id = %s', pg_temp.fx('PROMO_ONE'))],
        ['delete a performance with bookings',     format('DELETE FROM ticket.performance WHERE performance_id = %s', pg_temp.fx('P1'))]];
    i integer;
BEGIN
    FOR i IN 1 .. array_length(v_tests, 1) LOOP
        BEGIN
            EXECUTE v_tests[i][2];
            PERFORM pg_temp.ko('BR10', v_tests[i][1], 'accepted');
        EXCEPTION WHEN foreign_key_violation THEN
            PERFORM pg_temp.ok('BR10', v_tests[i][1], SQLERRM);
        END;
    END LOOP;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('SETUP', 'fixtures', 'unexpected error: ' || SQLERRM);
END $$;

DO $$
DECLARE v_p integer; v_left integer;
BEGIN
    INSERT INTO ticket.performance (event_id, hall_id, starts_at, ends_at)
    VALUES (pg_temp.fx('E1'), pg_temp.fx('T1'), now() + interval '5 days', now() + interval '5 days 2 hours')
    RETURNING performance_id INTO v_p;
    INSERT INTO ticket.price_list (performance_id, category_id, price)
    SELECT v_p, category_id, 700.00 FROM ticket.ticket_category WHERE code IN ('CAT1', 'CAT2');
    CALL ticket.create_seat_map(v_p);
    DELETE FROM ticket.performance WHERE performance_id = v_p;
    SELECT (SELECT count(*) FROM ticket.price_list WHERE performance_id = v_p)
         + (SELECT count(*) FROM ticket.seat_status WHERE performance_id = v_p)
         + (SELECT count(*) FROM ticket.seat_status_history WHERE performance_id = v_p) INTO v_left;
    IF v_left = 0 THEN
        PERFORM pg_temp.ok('BR10', 'delete a performance without bookings (positive)', 'price list, 15 seat statuses and 15 history rows deleted with it');
    ELSE
        PERFORM pg_temp.ko('BR10', 'delete a performance without bookings (positive)', v_left || ' rows left');
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR10', 'delete a performance without bookings (positive)', 'unexpected error: ' || SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- BR11: price-list and contract-term changes are audited (old, new, user, time)
-- ---------------------------------------------------------------------------------------------
DO $$
DECLARE r ticket.audit_log%ROWTYPE; v_p integer := pg_temp.fx('P2');
BEGIN
    SET LOCAL ROLE event_planner;
    UPDATE ticket.price_list SET price = 999.00
    WHERE performance_id = v_p AND category_id = (SELECT category_id FROM ticket.ticket_category WHERE code = 'CAT2');
    RESET ROLE;
    SELECT * INTO r FROM ticket.audit_log WHERE table_name = 'price_list' ORDER BY audit_id DESC LIMIT 1;
    IF r.old_value ->> 'price' = '500.00' AND r.new_value ->> 'price' = '999.00' AND r.changed_by = 'event_planner' THEN
        PERFORM pg_temp.ok('BR11', 'price change is audited', format('%s -> %s by %s at %s', r.old_value, r.new_value, r.changed_by, r.changed_at));
    ELSE
        PERFORM pg_temp.ko('BR11', 'price change is audited', coalesce(row_to_json(r)::text, 'no audit row'));
    END IF;

    SET LOCAL ROLE finance_officer;
    UPDATE ticket.organizer SET commission_rate = commission_rate + 1 WHERE organizer_id = 1;
    RESET ROLE;
    SELECT * INTO r FROM ticket.audit_log WHERE table_name = 'organizer' ORDER BY audit_id DESC LIMIT 1;
    IF (r.new_value ->> 'commission_rate')::numeric = (r.old_value ->> 'commission_rate')::numeric + 1
       AND r.changed_by = 'finance_officer' THEN
        PERFORM pg_temp.ok('BR11', 'contract-term change is audited', format('commission %s -> %s by %s', r.old_value ->> 'commission_rate', r.new_value ->> 'commission_rate', r.changed_by));
    ELSE
        PERFORM pg_temp.ko('BR11', 'contract-term change is audited', coalesce(row_to_json(r)::text, 'no audit row'));
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR11', 'price change is audited', 'unexpected error: ' || SQLERRM);
END $$;

DO $$
BEGIN
    SET LOCAL ROLE event_planner;
    INSERT INTO ticket.audit_log (table_name, operation, row_key, new_value) VALUES ('price_list', 'UPDATE', '{}', '{}');
    PERFORM pg_temp.ko('BR11', 'nobody can write the audit log directly', 'accepted');
EXCEPTION WHEN insufficient_privilege THEN
    PERFORM pg_temp.ok('BR11', 'nobody can write the audit log directly', SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- BR12: only finance officers and administrators read commission rate and contract fee
-- ---------------------------------------------------------------------------------------------
DO $$
DECLARE v_role text; v_x numeric;
BEGIN
    FOREACH v_role IN ARRAY ARRAY['box_office_clerk', 'door_staff', 'event_planner', 'marketing_officer', 'auditor'] LOOP
        BEGIN
            EXECUTE format('SET LOCAL ROLE %I', v_role);
            SELECT commission_rate INTO v_x FROM ticket.organizer LIMIT 1;
            RESET ROLE;
            PERFORM pg_temp.ko('BR12', v_role || ' reads commission_rate', 'allowed');
        EXCEPTION WHEN insufficient_privilege THEN
            PERFORM pg_temp.ok('BR12', v_role || ' reads commission_rate', SQLERRM);
        END;
    END LOOP;
    SET LOCAL ROLE finance_officer;
    SELECT commission_rate INTO v_x FROM ticket.organizer WHERE organizer_id = 2;
    RESET ROLE;
    PERFORM pg_temp.ok('BR12', 'finance_officer reads commission_rate (positive)', 'organizer 2: ' || v_x || ' %');
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BR12', 'finance_officer reads commission_rate (positive)', 'unexpected error: ' || SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- Bonus features
-- ---------------------------------------------------------------------------------------------
DO $$
BEGIN
    INSERT INTO ticket.performance (event_id, hall_id, starts_at, ends_at)      -- starts 15 min after P1 ends
    VALUES (pg_temp.fx('E2'), pg_temp.fx('T1'), now() + interval '4 hours 15 minutes', now() + interval '6 hours');
    PERFORM pg_temp.ko('BONUS', 'overlapping performance in the same hall (30-min changeover)', 'accepted');
EXCEPTION WHEN exclusion_violation THEN
    PERFORM pg_temp.ok('BONUS', 'overlapping performance in the same hall (30-min changeover)', SQLERRM);
END $$;

DO $$
DECLARE v_other integer; v_own integer;
BEGIN
    SET LOCAL ROLE demo_door;
    SELECT count(*) FILTER (WHERE ticket.venue_of_performance(performance_id) <> 1),
           count(*) FILTER (WHERE ticket.venue_of_performance(performance_id) = 1)
    INTO v_other, v_own FROM ticket.booking;
    RESET ROLE;
    IF v_other = 0 AND v_own > 0 THEN
        PERFORM pg_temp.ok('BONUS', 'row-level security: door staff see only their venue', format('%s bookings of venue 1, 0 of other venues', v_own));
    ELSE
        PERFORM pg_temp.ko('BONUS', 'row-level security: door staff see only their venue', format('own %s other %s', v_own, v_other));
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BONUS', 'row-level security: door staff see only their venue', 'unexpected error: ' || SQLERRM);
END $$;

DO $$
DECLARE v_b integer;
BEGIN
    CALL ticket.create_booking(11, pg_temp.fx('P5'), 'ONLINE', v_b);            -- P5 is at venue 2
    CALL ticket.hold_seats(v_b, ARRAY[pg_temp.seat(pg_temp.fx('T2'), 'TPA', 'A', 1)]);
    CALL ticket.confirm_booking(v_b);
    BEGIN
        SET LOCAL ROLE demo_door;                                               -- works at venue 1
        CALL ticket.check_in_ticket(v_b, 1, 'A');
        RESET ROLE;
        PERFORM pg_temp.ko('BONUS', 'door staff checks in at another venue', 'accepted');
    EXCEPTION WHEN insufficient_privilege THEN
        PERFORM pg_temp.ok('BONUS', 'door staff checks in at another venue', SQLERRM);
    END;
EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.ko('BONUS', 'door staff checks in at another venue', 'unexpected error: ' || SQLERRM);
END $$;

-- ---------------------------------------------------------------------------------------------
-- Summary (the last result), then everything is rolled back
-- ---------------------------------------------------------------------------------------------
SELECT n, result, rule, test, left(detail, 140) AS detail FROM test_result ORDER BY n;
SELECT count(*) FILTER (WHERE result = 'PASS') AS passed,
       count(*) FILTER (WHERE result = 'FAIL') AS failed,
       count(DISTINCT rule) FILTER (WHERE rule LIKE 'BR%') AS business_rules_tested
FROM test_result;

-- One summary line at the end of the Messages tab (pgAdmin shows only the last result, and the
-- last statement is the ROLLBACK).
DO $$
DECLARE v_pass int; v_fail int; v_rules int;
BEGIN
    SELECT count(*) FILTER (WHERE result = 'PASS'), count(*) FILTER (WHERE result = 'FAIL'),
           count(DISTINCT rule) FILTER (WHERE rule LIKE 'BR%')
      INTO v_pass, v_fail, v_rules FROM test_result;
    RAISE NOTICE 'SUMMARY  business-rule tests: % passed, % failed, % business rules tested', v_pass, v_fail, v_rules;
END $$;

ROLLBACK;
