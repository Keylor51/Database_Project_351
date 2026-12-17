-- G2.4 Write skew — SESSION B.

-- ===== Part 1: READ COMMITTED -> rule broken =====
-- STEP 3
BEGIN;
-- STEP 5: also 1 use left (A has not committed)
SELECT ticket.promo_uses_left(cc.promo()) AS uses_left;
-- STEP 7: a different row (other booking): no lock conflict with A
INSERT INTO ticket.promo_redemption (booking_id, promo_code_id) VALUES (cc.booking('B'), cc.promo());
-- STEP 9
COMMIT;

-- ===== Part 2: SERIALIZABLE =====
-- STEP 13
BEGIN ISOLATION LEVEL SERIALIZABLE;
-- STEP 15
SELECT ticket.promo_uses_left(cc.promo()) AS uses_left;
-- STEP 17
INSERT INTO ticket.promo_redemption (booking_id, promo_code_id) VALUES (cc.booking('B'), cc.promo());
-- STEP 19: ERROR could not serialize access due to read/write dependencies among transactions.
-- B read the redemption rows that A then changed (A's insert), and A read the rows B changed:
-- no serial order of A and B gives this result, so SSI aborts the one that commits last.
COMMIT;
-- STEP 20: (the failed COMMIT already ended the transaction; ROLLBACK is only needed when the
-- error comes at an earlier statement, so here it just warns "no transaction in progress")
ROLLBACK;

-- ===== Part 3: REPEATABLE READ is not enough =====
-- STEP 24
BEGIN ISOLATION LEVEL REPEATABLE READ;
-- STEP 26
SELECT ticket.promo_uses_left(cc.promo()) AS uses_left;
-- STEP 29: B's snapshot does not contain A's row, and B writes a different row than A, so
-- "could not serialize ... concurrent update" never happens: both commit, rule broken.
INSERT INTO ticket.promo_redemption (booking_id, promo_code_id) VALUES (cc.booking('B'), cc.promo());
-- STEP 30
COMMIT;

-- ===== Part 4: our fix under READ COMMITTED =====
-- STEP 35
BEGIN;
-- STEP 37: waits for A's lock on the promo_code row; after A's COMMIT the trigger counts again
-- (a new statement snapshot in READ COMMITTED), sees 3 of 3 and rejects with a clear message
CALL ticket.apply_promo(cc.booking('B'), 'CCPROMO');
-- STEP 39
ROLLBACK;
