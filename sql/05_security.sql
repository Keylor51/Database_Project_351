-- 05_security.sql — roles, least-privilege grants, row-level security.
--
-- Seven NOLOGIN group roles (scenario S4) and two demo login users for the clerk-like roles:
--   ticket_admin, box_office_clerk, door_staff, event_planner, finance_officer, marketing_officer, auditor
--   demo_clerk  (member of box_office_clerk, staff member of venue 1)   password demo_clerk_2026
--   demo_door   (member of door_staff,       staff member of venue 1)   password demo_door_2026
-- The privilege matrix is in docs/REPORT.md; tools/privilege_matrix.sql prints it from the catalog.
--
-- Principles
--   * PUBLIC gets nothing in schema ticket (no USAGE, no table rights, no EXECUTE).
--   * Clerk-like roles (box_office_clerk, door_staff) never write the balance tables seat_status and
--     performance.seats_remaining, nor booking / booking_line / payment / check_in: they call the
--     SECURITY DEFINER procedures, which are owned by ticket_admin and check the business rules.
--   * BR12: organizer.commission_rate and organizer.contract_fee are readable only by
--     finance_officer and ticket_admin. The others read v_organizer_directory; the auditor also gets
--     column-level SELECT on the other organizer columns, and reads contract changes in the audit
--     log through v_audit_log (confidential values removed).
--   * The auditor reads every table and view (organizer without the two confidential columns) and
--     changes nothing.
--   * Bonus: row-level security — door staff see and check in only bookings of their own venue.

SET search_path = ticket;

-- ---------------------------------------------------------------------------------------------
-- Roles
-- ---------------------------------------------------------------------------------------------
-- Roles belong to the whole server; 00_reset.sql drops them unless another database still uses
-- them. So they are created when missing, and their settings are (re)applied either way.
DO $$
DECLARE
    r text;
BEGIN
    FOREACH r IN ARRAY ARRAY['ticket_admin', 'box_office_clerk', 'door_staff', 'event_planner',
                             'finance_officer', 'marketing_officer', 'auditor'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', r);
        END IF;
        EXECUTE format('ALTER ROLE %I NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS', r);
    END LOOP;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'demo_clerk') THEN
        CREATE ROLE demo_clerk LOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'demo_door') THEN
        CREATE ROLE demo_door LOGIN;
    END IF;
END $$;
ALTER ROLE demo_clerk LOGIN PASSWORD 'demo_clerk_2026';
ALTER ROLE demo_door  LOGIN PASSWORD 'demo_door_2026';
GRANT box_office_clerk TO demo_clerk;
GRANT door_staff       TO demo_door;

DO $$
BEGIN
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO ticket_admin, box_office_clerk, door_staff, '
                   'event_planner, finance_officer, marketing_officer, auditor', current_database());
END $$;

-- ---------------------------------------------------------------------------------------------
-- Nothing for PUBLIC
-- ---------------------------------------------------------------------------------------------
REVOKE ALL ON SCHEMA ticket FROM PUBLIC;
REVOKE ALL ON ALL TABLES    IN SCHEMA ticket FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA ticket FROM PUBLIC;
REVOKE ALL ON ALL ROUTINES  IN SCHEMA ticket FROM PUBLIC;      -- functions are executable by PUBLIC by default
ALTER DEFAULT PRIVILEGES IN SCHEMA ticket REVOKE EXECUTE ON ROUTINES FROM PUBLIC;

GRANT USAGE ON SCHEMA ticket TO ticket_admin, box_office_clerk, door_staff, event_planner,
                                finance_officer, marketing_officer, auditor;

-- ---------------------------------------------------------------------------------------------
-- ticket_admin: everything; owner of every SECURITY DEFINER routine
-- ---------------------------------------------------------------------------------------------
GRANT ALL ON ALL TABLES    IN SCHEMA ticket TO ticket_admin;
GRANT ALL ON ALL SEQUENCES IN SCHEMA ticket TO ticket_admin;
GRANT EXECUTE ON ALL ROUTINES IN SCHEMA ticket TO ticket_admin;

DO $$
DECLARE
    r record;
BEGIN
    FOR r IN SELECT p.oid::regprocedure AS sig, p.prokind
             FROM pg_proc p
             WHERE p.pronamespace = 'ticket'::regnamespace AND p.prosecdef
    LOOP
        EXECUTE format('ALTER %s %s OWNER TO ticket_admin',
                       CASE r.prokind WHEN 'p' THEN 'PROCEDURE' ELSE 'FUNCTION' END, r.sig);
    END LOOP;
END $$;

-- read-only functions used by several roles
GRANT EXECUTE ON FUNCTION seat_map(integer), booking_total(integer), promo_uses_left(integer)
    TO box_office_clerk, door_staff, event_planner, finance_officer, marketing_officer, auditor;

-- ---------------------------------------------------------------------------------------------
-- box_office_clerk: sells tickets through the procedures; registers customers
-- ---------------------------------------------------------------------------------------------
GRANT SELECT ON venue, hall, section, seat, ticket_category, event, concert, theatre_play, film_screening,
                performance, price_list, seat_status, customer, booking, booking_line, promo_code,
                promo_redemption, payment
    TO box_office_clerk;
GRANT INSERT ON customer TO box_office_clerk;
GRANT UPDATE (full_name, phone, city) ON customer TO box_office_clerk;
GRANT SELECT ON v_seat_availability, v_open_bookings, v_booking_balance TO box_office_clerk;
GRANT EXECUTE ON PROCEDURE
    create_booking(integer, integer, sales_channel_t, integer, integer),
    hold_seats(integer, integer[]),
    apply_promo(integer, text),
    confirm_booking(integer),
    cancel_booking(integer),
    move_booking(integer, integer, integer[]),
    record_payment(integer, payment_method_t, numeric, integer)
    TO box_office_clerk;

-- ---------------------------------------------------------------------------------------------
-- door_staff: looks tickets up and checks them in (own venue only: row-level security below)
-- ---------------------------------------------------------------------------------------------
GRANT SELECT ON venue, hall, section, seat, event, performance, booking, booking_line, check_in TO door_staff;
GRANT SELECT (customer_id, full_name) ON customer TO door_staff;
GRANT EXECUTE ON PROCEDURE check_in_ticket(integer, integer, text) TO door_staff;
GRANT EXECUTE ON FUNCTION caller(), caller_venue_id() TO door_staff;          -- used by the RLS policies

-- ---------------------------------------------------------------------------------------------
-- event_planner: venues, seat maps, events, performances, prices, ushers
-- ---------------------------------------------------------------------------------------------
GRANT SELECT, INSERT, UPDATE, DELETE ON venue, hall, section, seat, ticket_category, event, concert,
                                        theatre_play, film_screening, usher_assignment
    TO event_planner;
GRANT SELECT, INSERT, DELETE ON performance TO event_planner;               -- DELETE: BR10 cascade
GRANT UPDATE (event_id, hall_id, starts_at, ends_at) ON performance TO event_planner;  -- not seats_remaining
GRANT SELECT, INSERT, DELETE ON price_list TO event_planner;
GRANT UPDATE (price) ON price_list TO event_planner;                        -- audited (BR11)
GRANT SELECT ON staff, seat_status, seat_status_history TO event_planner;
GRANT SELECT ON v_seat_availability, v_organizer_directory TO event_planner;
GRANT EXECUTE ON PROCEDURE create_seat_map(integer), block_seats(integer, integer[], boolean),
                           unblock_seats(integer, integer[])
    TO event_planner;

-- ---------------------------------------------------------------------------------------------
-- finance_officer: reads all data including contract terms; changes contract terms; refunds
-- ---------------------------------------------------------------------------------------------
GRANT SELECT ON ALL TABLES IN SCHEMA ticket TO finance_officer;
GRANT UPDATE (commission_rate, contract_fee, contract_start, contract_end) ON organizer TO finance_officer;
GRANT EXECUTE ON PROCEDURE record_refund(integer, numeric, text, integer) TO finance_officer;

-- ---------------------------------------------------------------------------------------------
-- marketing_officer: promo codes (only through the WITH CHECK OPTION view), sales analysis
-- ---------------------------------------------------------------------------------------------
GRANT SELECT ON customer, venue, hall, ticket_category, event, concert, theatre_play, film_screening,
                performance, price_list, booking, booking_line, promo_code, promo_redemption
    TO marketing_officer;
GRANT SELECT, INSERT, UPDATE ON v_marketing_promo_codes TO marketing_officer;
GRANT SELECT ON v_monthly_sales, v_seat_availability, v_organizer_directory TO marketing_officer;

-- ---------------------------------------------------------------------------------------------
-- auditor: reads everything, changes nothing
-- ---------------------------------------------------------------------------------------------
DO $$
DECLARE
    r record;
BEGIN
    FOR r IN SELECT c.relname FROM pg_class c
             WHERE c.relnamespace = 'ticket'::regnamespace AND c.relkind IN ('r', 'v')
               AND c.relname <> 'organizer'
    LOOP
        EXECUTE format('GRANT SELECT ON ticket.%I TO auditor', r.relname);
    END LOOP;
END $$;
GRANT SELECT (organizer_id, name, kind, email, phone, city, contract_start, contract_end)
    ON organizer TO auditor;                                                -- BR12: not the two confidential columns

-- views needed by the other roles in their reports
GRANT SELECT ON v_monthly_sales, v_booking_balance, v_organizer_directory, v_open_bookings,
                v_seat_availability, v_audit_log
    TO finance_officer;

-- ---------------------------------------------------------------------------------------------
-- Row-level security (bonus): door staff only see bookings, lines and check-ins of performances
-- at their own venue. Every other role sees all rows. The table owner (the build user) and
-- superusers bypass RLS; the SECURITY DEFINER procedures run as ticket_admin, which sees all rows,
-- and check_in_ticket checks the door staff member's venue itself.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION venue_of_performance(p_performance_id integer) RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ticket, pg_temp
RETURN (SELECT h.venue_id FROM performance p JOIN hall h ON h.hall_id = p.hall_id
        WHERE p.performance_id = p_performance_id);
ALTER FUNCTION venue_of_performance(integer) OWNER TO ticket_admin;
REVOKE ALL ON FUNCTION venue_of_performance(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION venue_of_performance(integer) TO door_staff, ticket_admin;

ALTER TABLE booking      ENABLE ROW LEVEL SECURITY;
ALTER TABLE booking_line ENABLE ROW LEVEL SECURITY;
ALTER TABLE check_in     ENABLE ROW LEVEL SECURITY;

CREATE POLICY booking_all_rows ON booking FOR ALL
    TO ticket_admin, box_office_clerk, event_planner, finance_officer, marketing_officer, auditor
    USING (true) WITH CHECK (true);
CREATE POLICY booking_door_own_venue ON booking FOR SELECT TO door_staff
    USING (venue_of_performance(performance_id) = caller_venue_id());

CREATE POLICY booking_line_all_rows ON booking_line FOR ALL
    TO ticket_admin, box_office_clerk, event_planner, finance_officer, marketing_officer, auditor
    USING (true) WITH CHECK (true);
CREATE POLICY booking_line_door_own_venue ON booking_line FOR SELECT TO door_staff
    USING (EXISTS (SELECT 1 FROM booking b WHERE b.booking_id = booking_line.booking_id));   -- booking's policy applies

CREATE POLICY check_in_all_rows ON check_in FOR ALL
    TO ticket_admin, box_office_clerk, event_planner, finance_officer, marketing_officer, auditor
    USING (true) WITH CHECK (true);
CREATE POLICY check_in_door_own_venue ON check_in FOR SELECT TO door_staff
    USING (EXISTS (SELECT 1 FROM booking b WHERE b.booking_id = check_in.booking_id));

-- Audit log: written only by the audit trigger (runs as ticket_admin). The auditor reads all rows
-- except organizer contract changes, which it reads masked through v_audit_log (BR12).
ALTER TABLE audit_log ENABLE ROW LEVEL SECURITY;
CREATE POLICY audit_log_write ON audit_log FOR INSERT TO ticket_admin WITH CHECK (true);
CREATE POLICY audit_log_read_all ON audit_log FOR SELECT TO ticket_admin, finance_officer USING (true);
CREATE POLICY audit_log_read_auditor ON audit_log FOR SELECT TO auditor USING (table_name <> 'organizer');
