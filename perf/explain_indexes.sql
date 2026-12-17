-- explain_indexes.sql — EXPLAIN (ANALYZE, BUFFERS) before and after the indexes of sql/07_indexes.sql.
-- Run after perf/generate_perf_data.sql:   bash perf/run_explain.sh [database]
--
-- ANALYZE runs first, so the planner has fresh statistics. "Before" is measured inside a transaction
-- in which the index is dropped; ROLLBACK brings the index back; "after" is measured with it.
-- Every query runs once untimed first so that both measurements read from a warm cache.

SET search_path = ticket;
SET client_min_messages = warning;
ANALYZE;

-- =============================================================================================
\echo '=== S1 (= Q19): seat status history of performance 22 in time order, running number of available seats'
\echo '--- BEFORE (no ix_ssh_performance_time)'
BEGIN;
DROP INDEX ix_ssh_performance_time;
SELECT count(*) FROM seat_status_history WHERE performance_id = 22;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT h.history_id, h.changed_at, h.action, h.seat_id, h.old_status, h.new_status, h.booking_id,
       sum(CASE WHEN h.new_status = 'AVAILABLE' THEN 1 ELSE 0 END
         - CASE WHEN h.old_status = 'AVAILABLE' THEN 1 ELSE 0 END)
           OVER (ORDER BY h.changed_at, h.history_id) AS available_after
FROM seat_status_history h
WHERE h.performance_id = 22
ORDER BY h.changed_at, h.history_id;
ROLLBACK;
\echo '--- AFTER'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT h.history_id, h.changed_at, h.action, h.seat_id, h.old_status, h.new_status, h.booking_id,
       sum(CASE WHEN h.new_status = 'AVAILABLE' THEN 1 ELSE 0 END
         - CASE WHEN h.old_status = 'AVAILABLE' THEN 1 ELSE 0 END)
           OVER (ORDER BY h.changed_at, h.history_id) AS available_after
FROM seat_status_history h
WHERE h.performance_id = 22
ORDER BY h.changed_at, h.history_id;

-- =============================================================================================
\echo '=== S2: every seat change made by the bookings of customer 17 (support desk: "what happened to my seats?")'
\echo '--- BEFORE (no ix_ssh_booking, no ix_booking_customer)'
BEGIN;
DROP INDEX ix_ssh_booking;
DROP INDEX ix_booking_customer;
SELECT count(*) FROM booking WHERE customer_id = 17;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT b.booking_id, b.status, h.changed_at, h.action, h.seat_id, h.new_status
FROM booking b
JOIN seat_status_history h ON h.booking_id = b.booking_id
WHERE b.customer_id = 17
ORDER BY h.changed_at;
ROLLBACK;
\echo '--- AFTER'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT b.booking_id, b.status, h.changed_at, h.action, h.seat_id, h.new_status
FROM booking b
JOIN seat_status_history h ON h.booking_id = b.booking_id
WHERE b.customer_id = 17
ORDER BY h.changed_at;

-- =============================================================================================
\echo '=== S3: seat changes per action on 20 November 2026 (Istanbul calendar day)'
\echo '--- BEFORE (no ix_ssh_local_day)'
BEGIN;
DROP INDEX ix_ssh_local_day;
SELECT count(*) FROM seat_status_history WHERE (changed_at AT TIME ZONE 'Europe/Istanbul')::date = DATE '2026-11-20';
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT h.action, count(*) AS changes
FROM seat_status_history h
WHERE (h.changed_at AT TIME ZONE 'Europe/Istanbul')::date = DATE '2026-11-20'
GROUP BY h.action
ORDER BY h.action;
ROLLBACK;
\echo '--- AFTER'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT h.action, count(*) AS changes
FROM seat_status_history h
WHERE (h.changed_at AT TIME ZONE 'Europe/Istanbul')::date = DATE '2026-11-20'
GROUP BY h.action
ORDER BY h.action;

-- =============================================================================================
\echo '=== N1: an available index that is NOT used — history of performances 10 and later (low selectivity)'
SELECT round(100.0 * count(*) FILTER (WHERE performance_id >= 10) / count(*), 1) AS pct_of_rows
FROM seat_status_history;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT h.action, count(*)
FROM seat_status_history h
WHERE h.performance_id >= 10
GROUP BY h.action;
\echo '--- the same filter for performances 1-3 (few rows): now the index is used'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT h.action, count(*)
FROM seat_status_history h
WHERE h.performance_id <= 3
GROUP BY h.action;

\echo '=== N2: for comparison, an equality lookup on lower(email) uses the expression index even on a 4-page table'
SELECT pg_relation_size('ticket.customer') / current_setting('block_size')::int AS customer_pages;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT customer_id, full_name FROM customer WHERE lower(email) = 'ayse.yilmaz@gmail.com';

\echo '=== index sizes'
SELECT indexrelid::regclass AS index_name, pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM pg_index
WHERE indrelid = 'ticket.seat_status_history'::regclass
ORDER BY pg_relation_size(indexrelid) DESC;
