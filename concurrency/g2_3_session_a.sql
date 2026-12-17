-- G2.3 Deadlock — SESSION A. Run 00_setup.sql first (the test bookings' holds are valid for
-- 10 minutes), then the steps of both files in STEP order.
-- Two sessions hold the same two seats (CCS-A1, CCS-A2) of one performance for different bookings,
-- locking the seat rows in opposite order.

-- ===== Part 1: opposite lock order -> deadlock =====
-- STEP 1
BEGIN;
-- STEP 3: A locks seat CCS-A1
SELECT seat_id, status FROM ticket.seat_status
WHERE performance_id = cc.perf() AND seat_id = cc.seat(1) FOR UPDATE;
-- STEP 5: A wants CCS-A2, which B holds -> A waits
SELECT seat_id, status FROM ticket.seat_status
WHERE performance_id = cc.perf() AND seat_id = cc.seat(2) FOR UPDATE;
-- (after B is aborted by the deadlock detector, A gets the lock and continues)
-- STEP 8
ROLLBACK;

-- ===== Part 2: fix — always lock in the same order (hold_seats sorts by seat_id) =====
-- STEP 9
BEGIN;
-- STEP 11: A holds CCS-A1, CCS-A2 for booking A (locks seat 1, then seat 2)
CALL ticket.hold_seats(cc.booking('A'), ARRAY[cc.seat(1), cc.seat(2)]);
-- STEP 13: B is waiting for seat 1 — no deadlock, because B also starts with seat 1
COMMIT;
-- STEP 15: both seats are HELD by booking A
SELECT ticket.seat_label(seat_id) AS seat, status, booking_id FROM ticket.seat_status
WHERE performance_id = cc.perf() AND seat_id IN (cc.seat(1), cc.seat(2)) ORDER BY seat_id;
