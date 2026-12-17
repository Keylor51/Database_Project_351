-- 99_cleanup.sql — removes the concurrency test data of 00_setup.sql (run as the build user).
-- Safe to run more than once. Also re-enables the promo-code trigger in case experiment G2.4
-- was stopped half-way.

SET search_path = ticket;
ALTER TABLE promo_redemption ENABLE TRIGGER trg_promo_redemption_check;

DO $$
DECLARE
    v_perf integer;
BEGIN
    SELECT p.performance_id INTO v_perf
    FROM performance p JOIN hall h ON h.hall_id = p.hall_id WHERE h.name = 'Concurrency Hall';
    IF v_perf IS NOT NULL THEN
        DELETE FROM seat_status_history WHERE performance_id = v_perf;      -- history first (FK to booking)
        DELETE FROM seat_status WHERE performance_id = v_perf;
        DELETE FROM promo_redemption WHERE booking_id IN (SELECT booking_id FROM booking WHERE performance_id = v_perf);
        DELETE FROM payment WHERE booking_id IN (SELECT booking_id FROM booking WHERE performance_id = v_perf);
        DELETE FROM booking WHERE performance_id = v_perf;                  -- lines go with their booking
        DELETE FROM performance WHERE performance_id = v_perf;              -- price list goes with it (BR10)
        DELETE FROM audit_log WHERE table_name = 'price_list' AND (row_key ->> 'performance_id')::int = v_perf;
    END IF;
    DELETE FROM seat WHERE section_id IN (SELECT section_id FROM section WHERE code = 'CCS');
    DELETE FROM section WHERE code = 'CCS';
    DELETE FROM hall WHERE name = 'Concurrency Hall';
    DELETE FROM promo_code WHERE code = 'CCPROMO';
END $$;

DROP SCHEMA IF EXISTS cc CASCADE;
