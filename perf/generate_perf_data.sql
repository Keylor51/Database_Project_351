-- generate_perf_data.sql — performance data for the index experiments (Part F).
-- Adds >= 300,000 historic rows to ticket.seat_status_history. NOT part of build.sh.
--
--   psql -v ON_ERROR_STOP=1 -d ladin_tickets -f perf/generate_perf_data.sql      (about 1-2 minutes)
--
-- What the rows are: while a performance is being planned, seats are blocked and unblocked again
-- (camera positions, technical checks). For every seat that has no other history than its INIT row
-- (about 22,500 seat/performance pairs), 7 BLOCK + UNBLOCK pairs are added, spread evenly between
-- the creation of the seat map and one day before the performance.
-- The rows go through trigger 1 like any other change, so every pair is checked and applied; each
-- seat ends AVAILABLE again and seats_remaining is unchanged. tools/check_seed.sql still passes.
-- The query results in sql/10_queries.sql (expected rows) refer to the data WITHOUT these rows.

SET search_path = ticket;
SET client_min_messages = warning;

BEGIN;
INSERT INTO seat_status_history (performance_id, seat_id, action, old_status, new_status, changed_at, changed_by)
SELECT ss.performance_id, ss.seat_id,
       CASE WHEN k % 2 = 1 THEN 'BLOCK'     ELSE 'UNBLOCK'   END::seat_action_t,
       CASE WHEN k % 2 = 1 THEN 'AVAILABLE' ELSE 'BLOCKED'   END::seat_status_t,
       CASE WHEN k % 2 = 1 THEN 'BLOCKED'   ELSE 'AVAILABLE' END::seat_status_t,
       date_trunc('minute', i.init_at + (p.starts_at - interval '1 day' - i.init_at) * (k / 15.0)::float8)
           + (k * interval '1 second'),
       'perf_generator'
FROM seat_status ss
JOIN performance p USING (performance_id)
JOIN (SELECT performance_id, seat_id, min(changed_at) AS init_at, count(*) AS n
      FROM seat_status_history GROUP BY performance_id, seat_id) i USING (performance_id, seat_id)
CROSS JOIN generate_series(1, 14) AS k
WHERE i.n = 1 AND ss.status = 'AVAILABLE'
ORDER BY ss.performance_id, ss.seat_id, k;
COMMIT;

ANALYZE seat_status_history;
ANALYZE seat_status;
ANALYZE performance;

SELECT count(*) AS history_rows,
       count(*) FILTER (WHERE changed_by = 'perf_generator') AS perf_rows,
       pg_size_pretty(pg_total_relation_size('ticket.seat_status_history')) AS table_size
FROM seat_status_history;
