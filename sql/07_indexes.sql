-- 07_indexes.sql — indexes of Ladin Tickets.
-- Measurements (EXPLAIN (ANALYZE, BUFFERS) before and after, with the 300,000+ performance rows):
-- perf/explain_indexes.sql, results in perf/results/explain_output.txt and docs/REPORT.md.
--
-- PostgreSQL indexes primary keys and UNIQUE constraints automatically, but NOT foreign-key
-- columns. An FK column without an index makes joins on it scan the child table, and makes every
-- DELETE / key check on the parent scan the child table too.

SET search_path = ticket;

-- ---------------------------------------------------------------------------------------------
-- Foreign-key indexes used by joins
-- ---------------------------------------------------------------------------------------------
CREATE INDEX ix_booking_customer    ON booking (customer_id);        -- customer -> bookings (slow query S2)
CREATE INDEX ix_booking_performance ON booking (performance_id);     -- performance -> bookings (Q1, Q2, views)
CREATE INDEX ix_booking_line_seat   ON booking_line (seat_id);       -- seat -> tickets (BR10 delete check)
CREATE INDEX ix_payment_booking     ON payment (booking_id);         -- v_booking_balance
CREATE INDEX ix_refund_booking      ON refund (booking_id);          -- v_booking_balance
CREATE INDEX ix_performance_event   ON performance (event_id);       -- event -> performances (Q1, Q10)
CREATE INDEX ix_usher_staff         ON usher_assignment (staff_id);  -- relational division Q14

-- ---------------------------------------------------------------------------------------------
-- Composite index (slow query S1 = Q19: seat history of one performance in time order)
--   (performance_id, changed_at, history_id):
--   * performance_id first: the query and the FK to seat_status select one performance with "=";
--     an equality column must come before a range/sort column to narrow the scan.
--   * changed_at, history_id next: inside one performance the index entries are already in the
--     order the query (and its running-sum window) needs, so there is no Sort node.
--   The other order (changed_at, performance_id) would have to read the whole time range of all
--   performances. The index also covers the FK (performance_id, seat_id) -> seat_status by its
--   first column, which DELETE ... CASCADE of a performance uses (BR10).
-- ---------------------------------------------------------------------------------------------
CREATE INDEX ix_ssh_performance_time ON seat_status_history (performance_id, changed_at, history_id);

-- ---------------------------------------------------------------------------------------------
-- Partial index on a foreign key (slow query S2: seat changes made by one customer's bookings)
--   Only HOLD / SALE / RELEASE rows have a booking (about 2 % of the history with the performance
--   data); INIT, BLOCK and UNBLOCK rows have booking_id NULL and are never looked up by booking.
--   Leaving them out makes the index about 50 times smaller than a full index on booking_id.
--   It is also the index for the FK seat_status_history.booking_id -> booking.
-- ---------------------------------------------------------------------------------------------
CREATE INDEX ix_ssh_booking ON seat_status_history (booking_id) WHERE booking_id IS NOT NULL;

-- Partial index for expire_holds(): only the few HELD bookings are in it.
CREATE INDEX ix_booking_open_holds ON booking (held_at) WHERE status = 'HELD';

-- Partial index on the holder of a seat (seat_status.booking_id -> booking; NULL for most seats).
CREATE INDEX ix_seat_status_booking ON seat_status (booking_id) WHERE booking_id IS NOT NULL;

-- ---------------------------------------------------------------------------------------------
-- Expression indexes
-- ---------------------------------------------------------------------------------------------
-- Slow query S3: all seat changes on one calendar day in Istanbul. The query filters on an
-- expression of changed_at, so a plain index on changed_at cannot be used for it; the index
-- stores the expression's value. (timezone('Europe/Istanbul', timestamptz) is IMMUTABLE.)
CREATE INDEX ix_ssh_local_day ON seat_status_history (((changed_at AT TIME ZONE 'Europe/Istanbul')::date));

-- Box office: find a customer by e-mail without caring about upper/lower case.
CREATE INDEX ix_customer_email_lower ON customer (lower(email));

ANALYZE;
