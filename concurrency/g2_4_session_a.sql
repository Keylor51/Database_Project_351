-- G2.4 Write skew — SESSION A. Run 00_setup.sql first, then the steps of both files in STEP order.
-- Promo code CCPROMO allows 3 redemptions and has 2: exactly ONE use is left (BR5).
-- Two bookings redeem it at the same time. Each counts the existing redemption rows, sees one use
-- left, and inserts its own row. The two transactions write DIFFERENT rows, so no row lock stops
-- them: together they break the rule that each of them checked.
--
-- Parts 1-3 show the anomaly of this "count, then insert" check, so our own trigger (which locks the
-- promo_code row first, see part 4) is switched off for them in step 1 and switched on in step 33.

-- STEP 1: switch the trigger off for parts 1-3 (only for this experiment)
ALTER TABLE ticket.promo_redemption DISABLE TRIGGER trg_promo_redemption_check;

-- ===== Part 1: READ COMMITTED -> rule broken =====
-- STEP 2
BEGIN;
-- STEP 4: 1 use left
SELECT ticket.promo_uses_left(cc.promo()) AS uses_left;
-- STEP 6
INSERT INTO ticket.promo_redemption (booking_id, promo_code_id) VALUES (cc.booking('A'), cc.promo());
-- STEP 8
COMMIT;
-- STEP 10: 4 redemptions of a code that allows 3
SELECT count(*) AS redemptions, max(pc.max_redemptions) AS max_redemptions
FROM ticket.promo_redemption r JOIN ticket.promo_code pc USING (promo_code_id) WHERE pc.code = 'CCPROMO';
-- STEP 11: undo for the next part
DELETE FROM ticket.promo_redemption WHERE booking_id IN (cc.booking('A'), cc.booking('B'));

-- ===== Part 2: SERIALIZABLE -> one transaction is aborted =====
-- STEP 12
BEGIN ISOLATION LEVEL SERIALIZABLE;
-- STEP 14
SELECT ticket.promo_uses_left(cc.promo()) AS uses_left;
-- STEP 16
INSERT INTO ticket.promo_redemption (booking_id, promo_code_id) VALUES (cc.booking('A'), cc.promo());
-- STEP 18: the first to commit wins
COMMIT;
-- STEP 21: 3 redemptions — the rule holds
SELECT count(*) AS redemptions FROM ticket.promo_redemption WHERE promo_code_id = cc.promo();
-- STEP 22: undo
DELETE FROM ticket.promo_redemption WHERE booking_id IN (cc.booking('A'), cc.booking('B'));

-- ===== Part 3: REPEATABLE READ is not enough =====
-- STEP 23
BEGIN ISOLATION LEVEL REPEATABLE READ;
-- STEP 25
SELECT ticket.promo_uses_left(cc.promo()) AS uses_left;
-- STEP 27
INSERT INTO ticket.promo_redemption (booking_id, promo_code_id) VALUES (cc.booking('A'), cc.promo());
-- STEP 28
COMMIT;
-- STEP 31: again 4 redemptions of a code that allows 3
SELECT count(*) AS redemptions FROM ticket.promo_redemption WHERE promo_code_id = cc.promo();
-- STEP 32: undo
DELETE FROM ticket.promo_redemption WHERE booking_id IN (cc.booking('A'), cc.booking('B'));
-- STEP 33: switch our trigger back on
ALTER TABLE ticket.promo_redemption ENABLE TRIGGER trg_promo_redemption_check;

-- ===== Part 4: our fix under READ COMMITTED — the trigger locks the promo_code row FOR UPDATE =====
-- STEP 34
BEGIN;
-- STEP 36: the trigger locks CCPROMO, counts 2 < 3, inserts
CALL ticket.apply_promo(cc.booking('A'), 'CCPROMO');
-- STEP 38
COMMIT;
-- STEP 40: 3 redemptions — the rule holds
SELECT count(*) AS redemptions FROM ticket.promo_redemption WHERE promo_code_id = cc.promo();
