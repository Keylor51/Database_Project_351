-- 21_security_tests.sql — least-privilege tests with SET ROLE.
--
-- For each of the seven roles and the two demo login users: at least one action that is allowed and
-- at least one that is denied. A denied action shows PostgreSQL's own message, normally
-- "permission denied for ..." (SQLSTATE 42501). Each line says whether the outcome is the expected one.
--
-- Run as the build user (e.g. postgres):   psql -d ladin_tickets -f sql/21_security_tests.sql
-- pgAdmin: Query Tool, F5; the lines are in the Messages tab, the summary is the last result.
-- Everything runs in one transaction that is rolled back.

BEGIN;
SET LOCAL search_path = ticket;
SET LOCAL client_min_messages = notice;   -- 00/06 set it to warning in the session

CREATE TEMP TABLE sec_result (n serial, role text, action text, expected text, outcome text, ok boolean, message text);

-- Runs p_sql as p_role (SET ROLE) and records whether it was allowed or denied.
CREATE FUNCTION pg_temp.try_as(p_role text, p_action text, p_sql text, p_expect_allowed boolean) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    v_allowed boolean;
    v_msg     text := '';
BEGIN
    BEGIN
        EXECUTE format('SET LOCAL ROLE %I', p_role);
        EXECUTE p_sql;
        RESET ROLE;
        v_allowed := true;
        RAISE EXCEPTION 'undo' USING ERRCODE = 'P0099';          -- undo the change, keep the outcome
    EXCEPTION
        WHEN SQLSTATE 'P0099' THEN NULL;
        WHEN insufficient_privilege THEN v_allowed := false; v_msg := SQLERRM;
    END;
    INSERT INTO sec_result (role, action, expected, outcome, ok, message)
    VALUES (p_role, p_action,
            CASE WHEN p_expect_allowed THEN 'allowed' ELSE 'denied' END,
            CASE WHEN v_allowed THEN 'allowed' ELSE 'denied' END,
            v_allowed = p_expect_allowed, v_msg);
    RAISE NOTICE '% % % %', CASE WHEN v_allowed = p_expect_allowed THEN 'PASS' ELSE 'FAIL' END,
        rpad(p_role, 17), rpad(CASE WHEN v_allowed THEN 'ALLOWED' ELSE 'DENIED' END, 8),
        p_action || CASE WHEN v_msg <> '' THEN '  -> ' || v_msg ELSE '' END;
END $$;

DO $$
BEGIN
    -- ticket_admin: everything in the schema, but it does not own the tables
    PERFORM pg_temp.try_as('ticket_admin', 'read contract terms',
        'SELECT commission_rate, contract_fee FROM ticket.organizer', true);
    PERFORM pg_temp.try_as('ticket_admin', 'update a contract term',
        'UPDATE ticket.organizer SET contract_fee = contract_fee + 1 WHERE organizer_id = 1', true);
    PERFORM pg_temp.try_as('ticket_admin', 'drop the booking table (only the owner may)',
        'DROP TABLE ticket.booking', false);

    -- box_office_clerk: reads the seat map, registers customers, sells only through procedures
    PERFORM pg_temp.try_as('box_office_clerk', 'read the seat map of performance 22',
        'SELECT * FROM ticket.seat_map(22)', true);
    PERFORM pg_temp.try_as('box_office_clerk', 'register a customer',
        $q$INSERT INTO ticket.customer (full_name, email, city) VALUES ('Test Müşteri', 'test.musteri@example.com', 'Istanbul')$q$, true);
    PERFORM pg_temp.try_as('box_office_clerk', 'change a seat status directly (balance table)',
        $q$UPDATE ticket.seat_status SET status = 'AVAILABLE', booking_id = NULL WHERE performance_id = 22 AND seat_id = 1$q$, false);
    PERFORM pg_temp.try_as('box_office_clerk', 'change seats_remaining directly (balance table)',
        'UPDATE ticket.performance SET seats_remaining = seats_remaining + 1 WHERE performance_id = 22', false);
    PERFORM pg_temp.try_as('box_office_clerk', 'insert a booking directly',
        $q$INSERT INTO ticket.booking (customer_id, performance_id, channel) VALUES (1, 120, 'ONLINE')$q$, false);
    PERFORM pg_temp.try_as('box_office_clerk', 'record a refund (finance only)',
        $q$CALL ticket.record_refund(1, 10.00, 'test')$q$, false);

    -- door_staff: reads bookings (own venue), checks in through the procedure
    PERFORM pg_temp.try_as('door_staff', 'read bookings',
        'SELECT count(*) FROM ticket.booking', true);
    PERFORM pg_temp.try_as('door_staff', 'set a booking to CHECKED_IN directly',
        $q$UPDATE ticket.booking SET status = 'CHECKED_IN' WHERE booking_id = 1$q$, false);
    PERFORM pg_temp.try_as('door_staff', 'read payments',
        'SELECT count(*) FROM ticket.payment', false);
    PERFORM pg_temp.try_as('door_staff', 'read customer e-mails',
        'SELECT email FROM ticket.customer', false);

    -- event_planner: prices, performances, seat maps; not the balance column, not contract terms
    PERFORM pg_temp.try_as('event_planner', 'change a price (audited)',
        'UPDATE ticket.price_list SET price = price + 10 WHERE performance_id = 120 AND category_id = 2', true);
    PERFORM pg_temp.try_as('event_planner', 'read the organizer directory view',
        'SELECT * FROM ticket.v_organizer_directory', true);
    PERFORM pg_temp.try_as('event_planner', 'change seats_remaining (balance column)',
        'UPDATE ticket.performance SET seats_remaining = 0 WHERE performance_id = 120', false);
    PERFORM pg_temp.try_as('event_planner', 'read commission_rate (BR12)',
        'SELECT commission_rate FROM ticket.organizer', false);

    -- finance_officer: reads everything incl. contract terms, changes contract terms
    PERFORM pg_temp.try_as('finance_officer', 'read commission_rate and contract_fee',
        'SELECT commission_rate, contract_fee FROM ticket.organizer', true);
    PERFORM pg_temp.try_as('finance_officer', 'change a commission rate (audited)',
        'UPDATE ticket.organizer SET commission_rate = 12.00 WHERE organizer_id = 1', true);
    PERFORM pg_temp.try_as('finance_officer', 'hold seats (box office only)',
        'CALL ticket.hold_seats(1, ARRAY[1])', false);
    PERFORM pg_temp.try_as('finance_officer', 'change a price',
        'UPDATE ticket.price_list SET price = 1 WHERE performance_id = 120', false);

    -- marketing_officer: promo codes only through the WITH CHECK OPTION view
    PERFORM pg_temp.try_as('marketing_officer', 'create a 15 % code through the view',
        $q$INSERT INTO ticket.v_marketing_promo_codes (code, discount_pct, valid_from, valid_to, max_redemptions)
           VALUES ('SECTEST15', 15, '2026-12-01', '2026-12-31', 20)$q$, true);
    PERFORM pg_temp.try_as('marketing_officer', 'create a code in the table directly',
        $q$INSERT INTO ticket.promo_code (code, discount_pct, valid_from, valid_to, max_redemptions)
           VALUES ('SECTEST50', 50, '2026-12-01', '2026-12-31', 20)$q$, false);
    PERFORM pg_temp.try_as('marketing_officer', 'read contract_fee (BR12)',
        'SELECT contract_fee FROM ticket.organizer', false);

    -- auditor: reads everything (also the audit log), changes nothing
    PERFORM pg_temp.try_as('auditor', 'read the audit log',
        'SELECT * FROM ticket.audit_log', true);
    PERFORM pg_temp.try_as('auditor', 'read the masked audit log view',
        'SELECT * FROM ticket.v_audit_log', true);
    PERFORM pg_temp.try_as('auditor', 'read seat history and payments',
        'SELECT (SELECT count(*) FROM ticket.seat_status_history), (SELECT count(*) FROM ticket.payment)', true);
    PERFORM pg_temp.try_as('auditor', 'read organizers without the confidential columns',
        'SELECT organizer_id, name, contract_end FROM ticket.organizer', true);
    PERFORM pg_temp.try_as('auditor', 'read contract_fee (BR12)',
        'SELECT contract_fee FROM ticket.organizer', false);
    PERFORM pg_temp.try_as('auditor', 'change a customer',
        $q$UPDATE ticket.customer SET city = 'Ankara' WHERE customer_id = 1$q$, false);
    PERFORM pg_temp.try_as('auditor', 'confirm a booking',
        'CALL ticket.confirm_booking(1)', false);

    -- demo users (LOGIN, members of the clerk-like roles)
    PERFORM pg_temp.try_as('demo_clerk', 'read open bookings view',
        'SELECT count(*) FROM ticket.v_open_bookings', true);
    PERFORM pg_temp.try_as('demo_clerk', 'delete a payment',
        'DELETE FROM ticket.payment WHERE payment_id = 1', false);
    PERFORM pg_temp.try_as('demo_door', 'read check-ins of own venue',
        'SELECT count(*) FROM ticket.check_in', true);
    PERFORM pg_temp.try_as('demo_door', 'insert a check-in directly',
        $q$INSERT INTO ticket.check_in (booking_id, line_no, gate, staff_id) VALUES (1, 1, 'A', 11)$q$, false);
    PERFORM pg_temp.try_as('demo_door', 'read the audit log',
        'SELECT * FROM ticket.audit_log', false);
END $$;

-- PUBLIC has nothing: a fresh role that is in no group cannot even see the schema
CREATE ROLE sec_test_nobody NOLOGIN;
DO $$
BEGIN
    PERFORM pg_temp.try_as('sec_test_nobody', 'read venues (PUBLIC has no rights)',
        'SELECT * FROM ticket.venue', false);
    PERFORM pg_temp.try_as('sec_test_nobody', 'call seat_map (no EXECUTE for PUBLIC)',
        'SELECT * FROM ticket.seat_map(1)', false);
END $$;

SELECT n, role, action, expected, outcome, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result,
       left(message, 90) AS message
FROM sec_result ORDER BY n;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed,
       count(DISTINCT role) AS roles_tested
FROM sec_result;

-- One summary line at the end of the Messages tab (pgAdmin shows only the last result, and the
-- last statement is the ROLLBACK).
DO $$
DECLARE v_pass int; v_fail int;
BEGIN
    SELECT count(*) FILTER (WHERE ok), count(*) FILTER (WHERE NOT ok) INTO v_pass, v_fail FROM sec_result;
    RAISE NOTICE 'SUMMARY  security tests: % passed, % failed', v_pass, v_fail;
END $$;

ROLLBACK;
