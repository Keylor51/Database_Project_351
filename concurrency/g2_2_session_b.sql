-- G2.2 Lost update under REPEATABLE READ — SESSION B.

-- STEP 2
BEGIN ISOLATION LEVEL REPEATABLE READ;
-- STEP 4: reads 15
SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf();
-- STEP 6: waits for A's row lock ...
UPDATE ticket.performance SET seats_remaining = 14 WHERE performance_id = cc.perf();
-- ... after A's COMMIT: ERROR could not serialize access due to concurrent update.
-- In REPEATABLE READ a transaction may not update a row that another transaction changed after
-- its snapshot was taken: B's value 14 was computed from a value that is no longer current.
-- STEP 8: the transaction is aborted; it can only be rolled back
ROLLBACK;
-- STEP 9: retry (what the application must do after a serialization error)
BEGIN ISOLATION LEVEL REPEATABLE READ;
-- STEP 11: the new snapshot sees A's 14
SELECT seats_remaining FROM ticket.performance WHERE performance_id = cc.perf();
-- STEP 12
UPDATE ticket.performance SET seats_remaining = 13 WHERE performance_id = cc.perf();
-- STEP 14
COMMIT;
