-- privilege_matrix.sql — prints the privilege matrix (role x table/view/routine) from the catalog.
--   psql -d ladin_tickets -f tools/privilege_matrix.sql
-- S = SELECT, I = INSERT, U = UPDATE, D = DELETE (lower case = only on some columns), X = EXECUTE.
-- Table-level privileges come from has_table_privilege, column-level ones from has_column_privilege
-- (for a role that has the right on some but not all columns), routines from has_function_privilege.
-- Row-level security (door staff: own venue only) is not shown here.

WITH roles(r, ord) AS (
    VALUES ('ticket_admin', 1), ('box_office_clerk', 2), ('door_staff', 3), ('event_planner', 4),
           ('finance_officer', 5), ('marketing_officer', 6), ('auditor', 7)
), rels AS (
    SELECT c.oid, c.relname, c.relkind
    FROM pg_class c
    WHERE c.relnamespace = 'ticket'::regnamespace AND c.relkind IN ('r', 'v')
), rel_priv AS (
    SELECT rels.relname::text AS relname, rels.relkind::text AS relkind, roles.r, roles.ord,
           concat_ws('',
             CASE WHEN has_table_privilege(roles.r, rels.oid, 'SELECT') THEN 'S'
                  WHEN EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid = rels.oid AND a.attnum > 0 AND NOT a.attisdropped
                               AND has_column_privilege(roles.r, rels.oid, a.attnum, 'SELECT')) THEN 's' END,
             CASE WHEN has_table_privilege(roles.r, rels.oid, 'INSERT') THEN 'I' END,
             CASE WHEN has_table_privilege(roles.r, rels.oid, 'UPDATE') THEN 'U'
                  WHEN EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid = rels.oid AND a.attnum > 0 AND NOT a.attisdropped
                               AND has_column_privilege(roles.r, rels.oid, a.attnum, 'UPDATE')) THEN 'u' END,
             CASE WHEN has_table_privilege(roles.r, rels.oid, 'DELETE') THEN 'D' END) AS p
    FROM rels CROSS JOIN roles
), routines AS (
    SELECT p.oid, p.proname || '()' AS relname, CASE p.prokind WHEN 'p' THEN 'P' ELSE 'F' END AS relkind
    FROM pg_proc p
    WHERE p.pronamespace = 'ticket'::regnamespace
      AND p.proname IN ('seat_map', 'booking_total', 'promo_uses_left', 'create_seat_map', 'block_seats',
                        'unblock_seats', 'create_booking', 'hold_seats', 'apply_promo', 'confirm_booking',
                        'cancel_booking', 'expire_holds', 'check_in_ticket', 'move_booking',
                        'record_payment', 'record_refund')
), routine_priv AS (
    SELECT routines.relname, routines.relkind, roles.r, roles.ord,
           CASE WHEN has_function_privilege(roles.r, routines.oid, 'EXECUTE') THEN 'X' ELSE '' END AS p
    FROM routines CROSS JOIN roles
), all_priv AS (
    SELECT * FROM rel_priv UNION ALL SELECT * FROM routine_priv
)
SELECT CASE relkind WHEN 'r' THEN 'table' WHEN 'v' THEN 'view' WHEN 'P' THEN 'procedure' ELSE 'function' END AS kind,
       relname AS object,
       max(p) FILTER (WHERE ord = 1) AS ticket_admin,
       max(p) FILTER (WHERE ord = 2) AS box_office_clerk,
       max(p) FILTER (WHERE ord = 3) AS door_staff,
       max(p) FILTER (WHERE ord = 4) AS event_planner,
       max(p) FILTER (WHERE ord = 5) AS finance_officer,
       max(p) FILTER (WHERE ord = 6) AS marketing_officer,
       max(p) FILTER (WHERE ord = 7) AS auditor
FROM all_priv
GROUP BY relkind, relname
ORDER BY CASE relkind WHEN 'r' THEN 1 WHEN 'v' THEN 2 WHEN 'F' THEN 3 ELSE 4 END, relname;
