-- G2.2 Lost update under REPEATABLE READ — SESSION A. Run 00_setup.sql first (or after
-- 99_cleanup.sql), then the steps of both files in STEP order.
-- The same naive read-modify-write as G2.1 part 1, but both transactions are REPEATABLE READ.

-- STEP 1
BEGIN ISOLATION LEVEL REPEATABLE READ;
-- STEP 3: reads 15 (the snapshot is taken here, at the first query)
SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf();
-- STEP 5
UPDATE ticket.performance SET seats_remaining = 14 WHERE performance_id = cc.perf();
-- STEP 7
COMMIT;
-- STEP 10: 14 — B's stale write was refused; B has to retry (steps 11-14)
SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf();
-- STEP 15: 13 after B's retry, correct
SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf();
-- STEP 16: back to the true value
UPDATE ticket.performance
SET seats_remaining = (SELECT count(*) FROM ticket.seat_status WHERE performance_id = cc.perf() AND status = 'AVAILABLE')
WHERE performance_id = cc.perf();
