-- G2.3 Deadlock — SESSION B.

-- ===== Part 1: opposite lock order -> deadlock =====
-- STEP 2
BEGIN;
-- STEP 4: B locks seat CCS-A2
SELECT seat_id, status FROM ticket.seat_status
WHERE performance_id = cc.perf() AND seat_id = cc.seat(2) FOR UPDATE;
-- STEP 6: B wants CCS-A1, which A holds, while A waits for B -> cycle.
-- After deadlock_timeout (1 s) PostgreSQL detects it and aborts one of the two transactions:
-- ERROR: deadlock detected
SELECT seat_id, status FROM ticket.seat_status
WHERE performance_id = cc.perf() AND seat_id = cc.seat(1) FOR UPDATE;
-- STEP 7
ROLLBACK;

-- ===== Part 2: fix — consistent lock order =====
-- STEP 10
BEGIN;
-- STEP 12: B asks for the seats in the opposite order (A2, A1), but hold_seats locks them sorted
-- by seat_id: B waits for seat 1 and holds nothing yet. After A's COMMIT it sees that the seat is
-- HELD by booking A and raises a clear error instead of a deadlock.
CALL ticket.hold_seats(cc.booking('B'), ARRAY[cc.seat(2), cc.seat(1)]);
-- STEP 14
ROLLBACK;
