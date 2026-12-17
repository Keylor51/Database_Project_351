-- 00_reset.sql — drops ONLY the project schema and the project roles.
-- Run as a superuser (e.g. postgres), because roles are cluster-wide objects.

SET client_min_messages = warning;

DROP SCHEMA IF EXISTS ticket CASCADE;

DO $$
DECLARE
    r text;
BEGIN
    FOREACH r IN ARRAY ARRAY[
        -- two demo login users (members of the clerk-like roles)
        'demo_clerk', 'demo_door',
        -- seven NOLOGIN group roles
        'ticket_admin', 'box_office_clerk', 'door_staff', 'event_planner',
        'finance_officer', 'marketing_officer', 'auditor']
    LOOP
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            -- remove what the role owns or was granted in THIS database (e.g. CONNECT)
            EXECUTE format('DROP OWNED BY %I', r);
            BEGIN
                EXECUTE format('DROP ROLE %I', r);
            EXCEPTION WHEN dependent_objects_still_exist THEN
                -- Roles belong to the whole server. If another database (e.g. a copy made by
                -- perf/run_explain.sh) still uses the role, it is kept; 05_security.sql reuses it.
                RAISE NOTICE 'role % is still used in another database, kept', r;
            END;
        END IF;
    END LOOP;
END $$;
