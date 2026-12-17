-- G2.1 Lost update — SESSION B (see g2_1_session_a.sql for how to run). READ COMMITTED.

-- ===== Part 1: naive read-modify-write -> lost update =====
-- STEP 2
BEGIN;
-- STEP 4: B also reads 15 (A has not written yet)
SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf();
-- STEP 6: B sold one seat, writes 15 - 1 -> waits for A's row lock
UPDATE ticket.performance SET seats_remaining = 14 WHERE performance_id = cc.perf();
-- STEP 8: after A's COMMIT, B's UPDATE went through and wrote 14 again
COMMIT;

-- ===== Part 2: fix 1 — SELECT ... FOR UPDATE =====
-- STEP 12
BEGIN;
-- STEP 14: waits until A commits, then reads A's value 14 (not 15)
SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf() FOR UPDATE;
-- STEP 17: 14 - 1
UPDATE ticket.performance SET seats_remaining = 13 WHERE performance_id = cc.perf();
-- STEP 18
COMMIT;

-- ===== Part 3: fix 2 — atomic UPDATE ... WHERE =====
-- STEP 22
BEGIN;
-- STEP 24: waits for A; after A's COMMIT PostgreSQL re-checks the WHERE on the new row version
--          (seats_remaining = 0), so nothing is updated: UPDATE 0, no row returned
UPDATE ticket.performance SET seats_remaining = seats_remaining - 1
WHERE performance_id = cc.perf() AND seats_remaining >= 1
RETURNING seats_remaining;
-- STEP 26
COMMIT;
