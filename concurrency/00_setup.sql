-- 00_setup.sql — test data for the concurrency experiments. Run once in ONE session, right before
-- an experiment (the holds of the test bookings are valid for 10 minutes), as the build user:
--     psql -d ladin_tickets -f concurrency/00_setup.sql
-- 99_cleanup.sql removes everything again.
--
-- Creates
--   * hall "Concurrency Hall" (venue 1) with section CCS = CAT1, one row of 15 seats (CCS-A1..A15)
--   * performance cc.perf() in that hall, 30 days from now, with price list and seat map
--     (seats_remaining = 15)
--   * four HELD online bookings: cc.booking('A') and cc.booking('B') are used by the two sessions,
--     X and Y already redeemed the promo code
--   * promo code CCPROMO with max_redemptions = 3 and 2 redemptions: exactly ONE use left
--   * schema cc with small lookup functions, so the session scripts need no ids:
--       cc.perf(), cc.booking('A'|'B'), cc.seat(n) (seat id of CCS-An), cc.promo()

SET search_path = ticket;

DO $$
DECLARE
    v_hall integer; v_sec integer; v_perf integer; v_b integer; v_promo integer; c integer;
BEGIN
    IF EXISTS (SELECT 1 FROM hall WHERE name = 'Concurrency Hall') THEN
        RAISE EXCEPTION 'concurrency test data already exists: run concurrency/99_cleanup.sql first';
    END IF;
    INSERT INTO hall (venue_id, name) VALUES (1, 'Concurrency Hall') RETURNING hall_id INTO v_hall;
    INSERT INTO section (hall_id, code, name, category_id)
    VALUES (v_hall, 'CCS', 'Concurrency Stalls', (SELECT category_id FROM ticket_category WHERE code = 'CAT1'))
    RETURNING section_id INTO v_sec;
    INSERT INTO seat (section_id, row_label, seat_no) SELECT v_sec, 'A', n FROM generate_series(1, 15) n;
    INSERT INTO performance (event_id, hall_id, starts_at, ends_at)
    VALUES (1, v_hall, date_trunc('day', now()) + interval '30 days 20 hours',
                       date_trunc('day', now()) + interval '30 days 22 hours')
    RETURNING performance_id INTO v_perf;
    INSERT INTO price_list (performance_id, category_id, price)
    SELECT v_perf, category_id, 500.00 FROM section WHERE section_id = v_sec;
    CALL create_seat_map(v_perf);

    INSERT INTO promo_code (code, discount_pct, valid_from, valid_to, max_redemptions)
    VALUES ('CCPROMO', 10, now() - interval '1 day', now() + interval '30 days', 3)
    RETURNING promo_code_id INTO v_promo;
    FOR c IN 1 .. 4 LOOP
        CALL create_booking(c, v_perf, 'ONLINE', v_b);
        IF c >= 3 THEN                                    -- X and Y: the two redemptions already made
            INSERT INTO promo_redemption (booking_id, promo_code_id) VALUES (v_b, v_promo);
        END IF;
    END LOOP;
END $$;

CREATE SCHEMA cc;
CREATE FUNCTION cc.perf() RETURNS integer LANGUAGE sql STABLE AS $$
    SELECT p.performance_id FROM ticket.performance p JOIN ticket.hall h ON h.hall_id = p.hall_id
    WHERE h.name = 'Concurrency Hall' $$;
CREATE FUNCTION cc.booking(p_who text) RETURNS integer LANGUAGE sql STABLE AS $$
    SELECT b.booking_id FROM ticket.booking b
    WHERE b.performance_id = cc.perf()
      AND b.customer_id = CASE p_who WHEN 'A' THEN 1 WHEN 'B' THEN 2 WHEN 'X' THEN 3 ELSE 4 END $$;
CREATE FUNCTION cc.seat(p_no integer) RETURNS integer LANGUAGE sql STABLE AS $$
    SELECT s.seat_id FROM ticket.seat s JOIN ticket.section sc ON sc.section_id = s.section_id
    WHERE sc.code = 'CCS' AND s.row_label = 'A' AND s.seat_no = p_no $$;
CREATE FUNCTION cc.promo() RETURNS integer LANGUAGE sql STABLE AS $$
    SELECT promo_code_id FROM ticket.promo_code WHERE code = 'CCPROMO' $$;

SELECT cc.perf() AS performance, cc.booking('A') AS booking_a, cc.booking('B') AS booking_b,
       cc.seat(1) AS seat_ccs_a1, cc.seat(2) AS seat_ccs_a2, cc.promo() AS promo,
       ticket.promo_uses_left(cc.promo()) AS promo_uses_left,
       (SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf()) AS seats_remaining;
