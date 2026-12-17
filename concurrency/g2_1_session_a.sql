-- G2.1 Lost update — SESSION A.   Open two sessions (two psql windows or two pgAdmin Query Tools),
-- run concurrency/00_setup.sql once, then run the steps of g2_1_session_a.sql and
-- g2_1_session_b.sql in the order of their STEP numbers (a step can wait: go on with the next one).
-- Default isolation level READ COMMITTED.
-- Story: two box-office sessions sell one seat each. A naive application reads seats_remaining and
-- writes back the number it computed ("read - 1"). (In our database clerks cannot do this: they have
-- no UPDATE right on performance; seats_remaining is changed only by trigger 1. The experiment runs
-- as the build user to show why.)

-- ===== Part 1: naive read-modify-write -> lost update =====
-- STEP 1
BEGIN;
-- STEP 3: A reads 15
SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf();
-- STEP 5: A sold one seat, writes 15 - 1
UPDATE ticket.performance SET seats_remaining = 14 WHERE performance_id = cc.perf();
-- STEP 7
COMMIT;
-- STEP 9: two seats were sold, but only one was subtracted: B overwrote A's update
SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf();

-- ===== Part 2: fix 1 — SELECT ... FOR UPDATE: B's read waits until A commits =====
-- STEP 10: reset to 15
UPDATE ticket.performance SET seats_remaining = 15 WHERE performance_id = cc.perf();
-- STEP 11
BEGIN;
-- STEP 13: A reads AND locks the row
SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf() FOR UPDATE;
-- STEP 15
UPDATE ticket.performance SET seats_remaining = 14 WHERE performance_id = cc.perf();
-- STEP 16
COMMIT;
-- STEP 19: 15 - 2 = 13, correct
SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf();

-- ===== Part 3: fix 2 — one atomic UPDATE ... WHERE that checks the condition =====
-- STEP 20: reset to 1 (the last seat)
UPDATE ticket.performance SET seats_remaining = 1 WHERE performance_id = cc.perf();
-- STEP 21
BEGIN;
-- STEP 23: A takes the last seat
UPDATE ticket.performance SET seats_remaining = seats_remaining - 1
WHERE performance_id = cc.perf() AND seats_remaining >= 1
RETURNING seats_remaining;
-- STEP 25
COMMIT;
-- STEP 27: 0, never negative, and B was told that no seat was left
SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf();
-- STEP 28: back to the true value (number of AVAILABLE seats)
UPDATE ticket.performance
SET seats_remaining = (SELECT count(*) FROM ticket.seat_status WHERE performance_id = cc.perf() AND status = 'AVAILABLE')
WHERE performance_id = cc.perf();
