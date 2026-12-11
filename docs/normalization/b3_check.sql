-- Part B3 — usher_assignment(performance_code, section_code, usher_id): 3NF but not BCNF.
--   F1: performance_code, section_code -> usher_id
--   F2: usher_id -> section_code
-- Shows (a) the 3NF table enforces F1 by its key but not F2,
--       (b) the BCNF decomposition enforces F2 by a key but loses F1,
--       (c) the fix we use: keep the 3NF table + an usher table + composite FK (both FDs declarative).
-- Self-contained, schema m1_b3, NOT part of build.sh.
-- pgAdmin: Query Tool > Open File > F5; PASS/FAIL lines appear in the Messages tab.

DROP SCHEMA IF EXISTS m1_b3 CASCADE;
CREATE SCHEMA m1_b3;
SET search_path = m1_b3;

-- (a) 3NF relation. Candidate keys: {performance_code, section_code} and {performance_code, usher_id}.
CREATE TABLE usher_assignment (
    performance_code text,
    section_code     text,
    usher_id         int  NOT NULL,
    PRIMARY KEY (performance_code, section_code),   -- F1
    UNIQUE (performance_code, usher_id)             -- second candidate key
);
INSERT INTO usher_assignment VALUES ('P1','STALLS',7), ('P1','BALCONY',8), ('P2','STALLS',7);

-- CHECK: (a) F2 violation is accepted by the 3NF table (redundancy anomaly):
INSERT INTO usher_assignment VALUES ('P3','BALCONY',7);          -- usher 7 now in two sections!
SELECT usher_id, count(DISTINCT section_code) AS sections FROM usher_assignment
GROUP BY usher_id HAVING count(DISTINCT section_code) > 1;
DELETE FROM usher_assignment WHERE performance_code = 'P3';

-- (b) BCNF decomposition on F2.
CREATE TABLE usher (usher_id int PRIMARY KEY, section_code text NOT NULL);          -- F2 by key
CREATE TABLE usher_perf (performance_code text, usher_id int REFERENCES usher,
                         PRIMARY KEY (performance_code, usher_id));
INSERT INTO usher SELECT DISTINCT usher_id, section_code FROM usher_assignment;
INSERT INTO usher_perf SELECT performance_code, usher_id FROM usher_assignment;

-- CHECK: (b) lossless: join equals the original (expected 0 rows):
(SELECT * FROM usher_assignment
 EXCEPT ALL SELECT p.performance_code, u.section_code, p.usher_id FROM usher_perf p JOIN usher u USING (usher_id))
UNION ALL
(SELECT p.performance_code, u.section_code, p.usher_id FROM usher_perf p JOIN usher u USING (usher_id)
 EXCEPT ALL SELECT * FROM usher_assignment);

-- CHECK: (b) F1 is lost: a second STALLS usher for P1 is accepted (expected 1 row showing 2 ushers):
INSERT INTO usher VALUES (9, 'STALLS');
INSERT INTO usher_perf VALUES ('P1', 9);                          -- no table can reject this
SELECT p.performance_code, u.section_code, count(*) AS ushers
FROM usher_perf p JOIN usher u USING (usher_id)
GROUP BY 1, 2 HAVING count(*) > 1;
DELETE FROM usher_perf WHERE usher_id = 9;

-- (c) Our fix: keep the 3NF table, add a composite FK to the usher table.
--     F1 is the primary key, F2 is enforced because (usher_id, section_code) must exist in usher,
--     and usher_id is the key of usher.
ALTER TABLE usher ADD UNIQUE (usher_id, section_code);
ALTER TABLE usher_assignment
    ADD FOREIGN KEY (usher_id, section_code) REFERENCES usher (usher_id, section_code);

-- CHECK: (c) both violations are now rejected:
DO $$
BEGIN
    BEGIN
        INSERT INTO m1_b3.usher_assignment VALUES ('P3','BALCONY',7);    -- breaks F2
        RAISE NOTICE 'FAIL: F2 violation accepted';
    EXCEPTION WHEN foreign_key_violation THEN
        RAISE NOTICE 'PASS: F2 violation rejected (usher 7 works in STALLS)';
    END;
    BEGIN
        INSERT INTO m1_b3.usher_assignment VALUES ('P1','STALLS',9);     -- breaks F1
        RAISE NOTICE 'FAIL: F1 violation accepted';
    EXCEPTION WHEN unique_violation THEN
        RAISE NOTICE 'PASS: F1 violation rejected (P1/STALLS already has an usher)';
    END;
END $$;

