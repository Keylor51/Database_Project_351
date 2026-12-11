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
            -- remove privileges the role still holds in this database (e.g. CONNECT)
            EXECUTE format('DROP OWNED BY %I', r);
            EXECUTE format('DROP ROLE %I', r);
        END IF;
    END LOOP;
END $$;
