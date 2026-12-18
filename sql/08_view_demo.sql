-- 08_view_demo.sql — demonstration of v_marketing_promo_codes WITH CHECK OPTION.
-- Runs after the seed. Changes nothing: every statement runs inside a block that is rolled back.
-- Prints PASS lines (psql: on screen; pgAdmin: Messages tab).

SET search_path = ticket;
SET client_min_messages = notice;   -- 00/06 set it to warning in the session

DO $$
DECLARE
    v_id  integer;
    v_pct numeric;
BEGIN
    SELECT promo_code_id INTO v_id FROM v_marketing_promo_codes ORDER BY promo_code_id LIMIT 1;

    -- 1. allowed: change the maximum number of redemptions through the view
    BEGIN
        UPDATE v_marketing_promo_codes SET max_redemptions = max_redemptions + 10
        WHERE promo_code_id = v_id;
        SELECT discount_pct INTO v_pct FROM promo_code WHERE promo_code_id = v_id;
        RAISE NOTICE 'PASS: allowed update through the view (promo code %, discount % %%, max_redemptions + 10)', v_id, v_pct;
        RAISE EXCEPTION 'undo' USING ERRCODE = 'P0001';          -- roll the change back
    EXCEPTION WHEN raise_exception THEN NULL;
    END;

    -- 2. rejected: a 50 % discount would make the row disappear from the view
    BEGIN
        UPDATE v_marketing_promo_codes SET discount_pct = 50 WHERE promo_code_id = v_id;
        RAISE NOTICE 'FAIL: 50 %% discount was accepted through the view';
    EXCEPTION WHEN with_check_option_violation THEN
        RAISE NOTICE 'PASS: update rejected by WITH CHECK OPTION: %', SQLERRM;
    END;

    -- 3. rejected: inserting a 40 % code through the view
    BEGIN
        INSERT INTO v_marketing_promo_codes (code, discount_pct, valid_from, valid_to, max_redemptions)
        VALUES ('MEGA40', 40, '2026-12-01', '2026-12-31', 50);
        RAISE NOTICE 'FAIL: 40 %% code was inserted through the view';
    EXCEPTION WHEN with_check_option_violation THEN
        RAISE NOTICE 'PASS: insert rejected by WITH CHECK OPTION: %', SQLERRM;
    END;
END $$;
