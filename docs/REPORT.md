---
title: "Project 03 — S4 Event Ticketing (Ladin Tickets)"
subtitle: "Final report · CMPE 351 · Yusuf Selim · schema ticket · PostgreSQL 16/17"
---

# 1. Overview

Ladin Tickets sells tickets for concerts, theatre plays and film screenings at six venues in six
cities, online and at box offices. The database `ticket` stores venues, halls, sections and seats,
organizers with confidential contracts, events with three subtypes, performances with price lists,
the live seat map of every performance with its full history, bookings and tickets, promo codes,
payments, refunds, check-ins, staff and ushers, and an audit log.

| What | Where |
|----------|----------|
| Build from an empty database (1–2 s, 9 files) | `./build.sh ladin_tickets` |
| Business-rule tests (54 PASS) · security tests (38 PASS) | `sql/20_tests.sql` · `sql/21_security_tests.sql` |
| Data checks (48 PASS) · query row counts (21 OK) | `tools/check_seed.sql` · `tools/check_queries.py` |
| Performance data (315,840 rows) + EXPLAIN before/after | `perf/run_explain.sh` → `perf/results/explain_output.txt` |
| Concurrency experiments (two sessions) + real timelines | `concurrency/` → `concurrency/RESULTS.md` |
| Detailed documents | `docs/requirements.md`, `docs/er_notes.md`, `docs/mapping.md`, `docs/normalization.md`, `docs/b4.md` |

# 2. Requirements and assumptions

| Actor (role) | Main tasks |
|-------|----------------|
| Box-office clerk (`box_office_clerk`) | seat map, register customers, create/hold/confirm/cancel/move bookings, promo codes, payments — only through procedures |
| Door staff (`door_staff`) | look up tickets, check them in at a gate — own venue only |
| Event planner (`event_planner`) | venues, halls, seats, events, performances, price lists, seat blocks, usher assignments |
| Finance officer (`finance_officer`) | contract terms (confidential), refunds, revenue reports |
| Marketing officer (`marketing_officer`) | promo codes (≤ 30 % through a view), sales analysis |
| Administrator (`ticket_admin`) | everything; owns the SECURITY DEFINER routines |
| Auditor (`auditor`) | reads everything, changes nothing |

Main assumptions (all 19 in `docs/requirements.md`): amounts in TRY `numeric(10,2)`; VAT 20 %;
service fee 10.00 TRY per ticket; the promo discount applies to ticket prices only, never to the
fee. A booking belongs to one performance and one customer; a line is one ticket for one seat.
A hold lasts 10 minutes; older holds become EXPIRED (`expire_holds`). Payments are accepted for
HELD/CONFIRMED/CHECKED_IN bookings, refunds only for CANCELLED ones. Check-in is open from 3 hours
before the start until the end. A move keeps the line prices and needs the same category per line.
The data covers 1 Jan–31 Dec 2026 with a snapshot on 26 Dec 2026, 23:00.
**Open point:** BR12 (only finance and administrators read contract terms) conflicts with "the
auditor reads everything". BR12 wins: the auditor reads all other organizer columns and the
audit log, with contract values removed (`v_audit_log`).

# 3. ER diagram

The full diagram (Chen notation) is `docs/ER.pdf`; it is shown on the next page. It has 20 entity
types. **Weak entities:** SEAT (partial key row + number, owner SECTION) and BOOKING_LINE (partial
key line_no, owner BOOKING). **M:N with attributes:** PRICE_LIST (performance–category, *price*),
USHER_ASSIGNMENT (staff–performance, *section*), SEAT_STATUS (performance–seat, *status*).
**Recursive:** SUPERVISES on STAFF. **Specialization:** EVENT → CONCERT / THEATRE_PLAY /
FILM_SCREENING, total and disjoint.

**Specialization decision.** We chose a supertype table plus one table per subtype instead of one
table with nullable columns. Subtype attributes can be NOT NULL and get simple CHECKs (e.g.
`age_limit BETWEEN 0 AND 18`), and no row carries six meaningless NULLs. Disjointness is
declarative: every subtype row repeats a fixed `kind` and references `event (event_id, kind)`.
Totality needs a deferred constraint trigger (`trg_event_subtype`). The price is one join for
subtype details; the queries mostly need only the supertype.

<div class="pb"></div>

<img src="er/ER_rot.png" class="er" alt="ER diagram">

*ER diagram v1 (rotated). Vector version: docs/ER.pdf.*

<div class="pb"></div>

# 4. Mapping (B1)

| ER construct | Rule applied | Result |
|----|---------|----------|
| Strong entity | relation, key → PK (surrogate identity); every natural key UNIQUE | 14 tables |
| Weak entity | PK = owner key + partial key; FK to owner ON DELETE CASCADE | `booking_line` PK (booking_id, line_no); `seat` keeps (section_id, row_label, seat_no) UNIQUE and gets `seat_id`, because the procedures take `seat_ids integer[]` |
| 1:N | FK on the N side, NOT NULL when participation is total | e.g. `performance.event_id NOT NULL`, `booking.clerk_id` NULL for online sales |
| M:N with attributes | own relation, PK = both FKs, attributes as columns | `price_list`, `seat_status`, `usher_assignment` (PK (performance, section), UNIQUE (performance, staff)) |
| Recursive | FK to the same table, named by role | `staff.supervisor_id` |
| Specialization | class tables with typed FK `(event_id, kind)` | `event` + `concert`, `theatre_play`, `film_screening` |

25 tables in total. Every FK has an explicit `ON DELETE` and `ON UPDATE RESTRICT` (the keys are
never updated). The non-default actions follow BR10. **CASCADE** is used from `price_list`,
`seat_status`, `seat_status_history` and `usher_assignment` to `performance`, from `booking_line`
to `booking`, and from the subtypes to `event`. A performance with bookings stays protected by
`booking.performance_id RESTRICT`.

# 5. Normalization (Part B)

**B2 — legacy export.** `seats` holds a list ("PAR-C12, PAR-C13"), a repeating group, so the table
is not in 1NF. The fix is one row per seat (`seat_code`). `order_no` and `seat_code` appear on no
right-hand side, and {order_no, seat_code}⁺ contains all 16 attributes, while {order_no}⁺ and
{seat_code}⁺ do not. So **{order_no, seat_code} is the only candidate key**.
2NF is violated by `order_no → order_date, customer_email, performance_code` (part of the key).
3NF is violated by `customer_email →`, `performance_code →`, `event_code →`, `hall_code →` and
`category_code → list_price` (non-key determinants). The result has seven relations: CUSTOMER,
EVENT, HALL, PERFORMANCE, SALES_ORDER, CATEGORY, ORDER_SEAT. Every determinant is a key, so all
are **BCNF**. Every split was on X → (X⁺ − X) with X the key of one side, so the decomposition is
**lossless**. `b2_check.sql` joins the parts back and gets **0 rows** with `EXCEPT ALL` in both
directions. It is **dependency-preserving**, because every FD lies inside one relation, as its key.
*Extra question:* prices are per performance (`price_list`, key performance + category), so
`category_code → list_price` no longer holds. `paid_price` must be stored, because BR4 freezes the
price at booking time and BR5/BR9 add a promo discount, fee and VAT that cannot be derived later.

**B3 — usher_assignment.** F1: performance, section → usher and F2: usher → section. The keys are
{performance, section} and {performance, usher}, so all attributes are prime. The relation is in
3NF (F2's right side is prime) but **not BCNF** (`usher` is not a superkey). The BCNF split
USHER(usher, section) + USHER_PERF(performance, usher) is lossless, but **F1 is lost**: no table
holds performance and section together. `b3_check.sql` shows PostgreSQL accepting a second usher
for one section. Remedies are a trigger, or keeping the 3NF table with a composite FK
`(usher, section) → usher(usher, section)`. In Ladin, F2 is not a business rule (Q14 needs ushers
in several sections), so the implemented table is in BCNF.

**B4 — own tables** (`docs/b4.md`). `booking_line` (keys {booking, line_no} and {booking, seat}),
`price_list` (key {performance, category}), `performance` (keys {performance_id} and
{hall, starts_at}) and `customer` (keys {customer_id} and {email}): every determinant is a
candidate key, so all four are BCNF. `booking` is deliberately not BCNF:
{subtotal, discount, fee} → vat, total. This is guarded by CHECK constraints.

# 6. Business-rule enforcement

| Rule | Enforced by (object names) | Test |
|--------|--------------------|--|
| BR1 one status per seat, never twice, remaining ≥ 0 | PK `seat_status (performance_id, seat_id)`; CHECK `performance_seats_remaining_ck`; trigger 1 `trg_seat_history_apply` checks the transition against the locked current row | 3 |
| BR2 confirm rules | procedure `confirm_booking` (≥ 1 line, hold ≤ 10 min, every seat HELD by the booking) | 3 |
| BR3 status flow, release, check-in once | trigger 2 `trg_booking_status`; `trg_booking_release` (RELEASE rows on EXPIRED/CANCELLED); PK `check_in (booking_id, line_no)`; `trg_check_in_check`, `trg_check_in_status`; `check_in_ticket` | 6 |
| BR4 price frozen at booking | trigger 3 `trg_booking_line_price` fills `unit_price` from the price list if not given; nothing links a line to the price list | 2 |
| BR5 promo validity, max, one per booking | PK `promo_redemption (booking_id)`; `trg_promo_redemption_check` locks the promo row FOR UPDATE and counts the rows | 3 |
| BR6 history explains the seat map | trigger 1 (only way to change `seat_status` and `seats_remaining`); `trg_history_append_only`; no write grants to clerks | 3 |
| BR7 move all or nothing | `move_booking` (same event, category per line, savepoint block) | 4 + G1 |
| BR8 refunds ≤ payments | `trg_refund_check` (CANCELLED only, sum check under a booking row lock) | 3 |
| BR9 total formula, payments ≤ total | CHECKs `booking_vat_ck`, `booking_total_ck`; `trg_booking_line_totals` → `recalc_booking`; `trg_payment_check` | 3 |
| BR10 delete rules | FKs ON DELETE RESTRICT; CASCADE from price list, seat map, history to performance | 8 |
| BR11 audit | trigger 4 `trg_audit` (SECURITY DEFINER) on `price_list` and `organizer` contract columns → `audit_log` (jsonb old/new, user, time) | 3 |
| BR12 confidential terms | no table SELECT on `organizer` for other roles; column grants; `v_organizer_directory`; `v_audit_log` | 6 |

# 7. Design decisions

* **Every seat change is a history row.** Procedures never update `seat_status` themselves. They
  insert HOLD/SALE/RELEASE/BLOCK/UNBLOCK rows and trigger 1 applies them, so BR6 holds by
  construction. A statement-level trigger counts the AVAILABLE rows when a seat map is created.
* **Locks in a fixed order.** `hold_seats`, `confirm_booking` and `move_booking` lock all seat rows
  sorted by (performance_id, seat_id) before changing any (deadlock prevention, G2.3).
  Promo redemptions lock the promo code row (write-skew prevention, G2.4).
* **Caller identity.** Inside a SECURITY DEFINER routine `current_user` is the owner. `caller()`
  reads the `role` setting (kept by SET ROLE), else `session_user`. It maps the database user to
  the staff member (clerk of a sale, door staff of a check-in) and to the audit log user.
* **Seed through the triggers.** `sql/06_seed.sql` (generated by `tools/gen_seed.py`) inserts
  history rows in time order, and the triggers build the seat map, `seats_remaining` and booking
  totals. 48 checks in `tools/check_seed.sql` confirm volumes and consistency.
* **Clock-independent tests.** The tests create their own halls and performances relative to
  `now()` and roll everything back, so they pass on any date.

# 8. Query results summary (`sql/10_queries.sql`)

Every query is one SELECT with a comment (question + expected rows); `tools/check_queries.py`
confirms all 21 row counts. A sold ticket = line of a CONFIRMED/CHECKED_IN booking. Revenue =
subtotal − discount. Total 2026 ticket revenue: **1,579,578.40 TRY** (Q1 = Q16 grand total =
`v_monthly_sales`).

| Q | Rows | Result in short |
|-|--|--------------------|
| 1 | 40 | top event *Bir Yaz Gecesi Rüyası*: 4 performances, 196 tickets, 194,787.60 TRY |
| 2 | 4 | performances below 10 % remaining, e.g. 22 (13 of 184 seats left, 7.1 %) |
| 3a / 3b | 80 / 80 | customers without a confirmed booking — LEFT JOIN … IS NULL and NOT EXISTS agree |
| 4 | 12 | Jan: 74 bookings, 203,983.00 net, average 3,343.51 (all 12 months, empty months as 0) |
| 5 | 18 | top 3 events per city with `rank()` (6 cities × 3) |
| 6 | 2 | clerks above the clerk average (Zeynep Eren 258,180.96; Serkan Yıldırım 209,506.80) |
| 7 | 27 | events without a sale in the last 90 days of the data |
| 8 | 0 | stored total = total from lines, discount, fee, VAT for every booking |
| 9 | 1 | Dec performance short of ushers: 114 (3 sections sold, 2 with an usher) |
| 10 | 131 | cheapest price per event and category vs premiere (e.g. VIP 3,330 vs 3,820) |
| 11 | 44 | staff, supervisor (self-join), venue headcount |
| 12 | 3 | KIS10 100 %, YAZ20 87.5 %, OGRENCI10 87.3 % of max redemptions |
| 13 | 12 | days booked ahead by kind and quarter (concert Q1: 17.5 days) |
| 14 | 2 | ushers in every section of hall 1 (NOT EXISTS … NOT EXISTS) |
| 15 | 13 | 7 customer cities without a venue, 6 with both (EXCEPT, INTERSECT) |
| 16 | 19 | revenue per venue and hall, venue subtotals and grand total (ROLLUP) |
| 17 | 12 | share of tickets sold in the last 7 days per month (Jan 62.2 %) |
| 18 | 40 | ABC: 19 A, 12 B, 9 C events (window running sum) |
| 19 | 547 | history of performance 22 with running available seats, ends at 13 = `seats_remaining` |
| 20 | 111 | late check-ins with minutes late and late arrivals per customer |

**Views** (`sql/04_views.sql`): `v_seat_availability` (capacity, held, sold, blocked, available,
flag at ≥ 90 % sold: 4 performances), `v_open_bookings`, `v_monthly_sales`, `v_booking_balance`
(payments and refunds aggregated separately, so no join fan-out), `v_organizer_directory` (no
commission rate, no contract fee). The updatable view `v_marketing_promo_codes` has
`WHERE discount_pct <= 30 WITH CHECK OPTION`. `sql/08_view_demo.sql` shows an allowed update, then
a 50 % update and a 40 % insert rejected with *new row violates check option*.

# 9. Functions, procedures and triggers

**Functions:** `seat_map(performance_id)` (table function: seat label, section, category, price,
status), `booking_total(booking_id)` (BR9 from the lines, independent of the stored total),
`promo_uses_left(promo_code_id)` (counted over the redemption rows).
**Required procedures:** `hold_seats`, `confirm_booking`, `check_in_ticket`, `move_booking`.
**Helpers for the clerk-like roles:** `create_booking`, `apply_promo`, `cancel_booking`,
`expire_holds`, `record_payment`, `record_refund`, `create_seat_map`, `block_seats`,
`unblock_seats`. Every procedure checks its rules first and raises messages that name the objects
and numbers, e.g. *seat TPA-A1 of performance 125 is SOLD to booking 666, cannot hold it for
booking 668*, or *the hold of booking 669 is 11.0 minutes old (limit 10), cannot confirm it*.

**Savepoints.** `move_booking` moves the lines inside `BEGIN … EXCEPTION`, which is a savepoint.
When line 2 fails after line 1 was moved, PostgreSQL rolls back to the savepoint, and the handler
raises one error: *booking 672 was not moved to performance 126: line 2: new seat TPA-A5 is CAT1,
but the old seat TBA-A2 is CAT2 …; no seat was changed*. `expire_holds` uses one exception block
per booking, so one failing booking is skipped and the others still expire.
**Atomicity (G1):** a CALL is one statement, so any error undoes everything the procedure did.
Two tests show it. `hold_seats` failing at its 3rd seat leaves no line and no held seat;
`move_booking` failing at line 2 leaves the booking on its old performance with both old seats
SOLD.

**Triggers:** (1) `trg_seat_history_apply`, (2) `trg_booking_status`, (3) `trg_booking_line_price`
+ `trg_booking_line_totals`, (4) `trg_audit` (on `price_list` and `organizer`) — 6 triggers. Eleven
more keep the seat-map counter, BR3/BR5/BR8/BR9, the append-only history, usher assignments and the
total specialization (17 in total).

# 10. Indexes and EXPLAIN

The performance data is 315,840 BLOCK/UNBLOCK rows: 7 pairs per untouched seat, all applied
through trigger 1, so `check_seed.sql` still passes. With it the history table has **344,299 rows
(59 MB with indexes)**. `ANALYZE` ran before every measurement. Each "before" ran in a
transaction with the index dropped, then ROLLBACK, with a warm cache.

| Query | Index (kind) | Before | After |
|------|-------|-------|------|
| S1 = Q19: history of performance 22 in time order (729 rows) | `ix_ssh_performance_time (performance_id, changed_at, history_id)` — **composite** | Parallel Seq Scan, 114,523 rows removed per worker, Sort; 3,978 buffers, **15.6 ms** | Index Scan, no Sort; 69 buffers, **0.46 ms** |
| S2: seat changes of customer 17's bookings | `ix_booking_customer` — **FK** · `ix_ssh_booking (booking_id) WHERE booking_id IS NOT NULL` — **partial FK** | Hash Join over a Parallel Seq Scan of 344k rows; 4,098 buffers, **27.6 ms** | Bitmap Index Scan on booking + Merge Join with Index Scan; 12 buffers, **0.12 ms** |
| S3: changes per action on 20 Nov 2026 (Istanbul day) | `ix_ssh_local_day (((changed_at AT TIME ZONE 'Europe/Istanbul')::date))` — **expression** | Parallel Seq Scan evaluating the expression for every row; 3,960 buffers, **40.8 ms** | Index Scan on the stored expression; 4 buffers, **0.06 ms** |

**Reading the plans.** In S1, `performance_id` comes first because the query and the FK use
equality on it. Inside one performance the entries are already ordered by `(changed_at,
history_id)`, so the Sort node disappears and the window function streams. In S2 the planner
switches from a hash join that reads the whole history to a merge join on two small,
index-ordered inputs. The partial index is **64 kB**, compared with 7.4 MB for the primary key,
because 98 % of the rows have no booking. In S3 only an index on the same expression can serve a
filter on that expression. A plain index on `changed_at` could not be used.
**Index not used (N1).** `WHERE performance_id >= 10` selects **92.7 %** of the rows. Even with
`ix_ssh_performance_time` available, the planner takes a Parallel Seq Scan (34 ms). Reading
almost all pages sequentially is cheaper than random index lookups for almost every row, and the
statistics (histogram on `performance_id`) tell it so. For `performance_id <= 3` (2 %) the same
index is used (Bitmap scan, 1.6 ms). The other indexes are FK indexes for joins and deletes
(`booking.performance_id`, `payment.booking_id`, …) and the partial `booking (held_at) WHERE
status = 'HELD'` used by `expire_holds`.

# 11. Concurrency (G2)

Scripts are in `concurrency/g2_N_session_a|b.sql` with numbered steps. The full real output of
two connections is in `concurrency/RESULTS.md` (generated by `tools/run_concurrency.py`). Test
data comes from `00_setup.sql`: a performance with 15 seats, and promo code CCPROMO with 1 of 3
uses left.

**G2.1 Lost update (READ COMMITTED).** A naive application reads `seats_remaining` and writes back
"read − 1".

| # | Session A | Session B |
|-|----------|----------|
| 1–4 | `BEGIN; SELECT seats_remaining` → 15 | `BEGIN; SELECT seats_remaining` → 15 |
| 5–6 | `UPDATE … = 14` → UPDATE 1 | `UPDATE … = 14` → *waits* |
| 7–8 | `COMMIT` | → UPDATE 1, `COMMIT` |
| 9 | `SELECT` → **14** (2 seats sold, 1 subtracted: A's update is lost) | |
| 13–19 | **Fix 1:** `SELECT … FOR UPDATE` → 15; `UPDATE = 14`; `COMMIT` | `SELECT … FOR UPDATE` *waits* → 14; `UPDATE = 13`; `COMMIT` → **13** |
| 20–27 | **Fix 2** (last seat): `UPDATE … SET x = x − 1 WHERE … AND x >= 1 RETURNING` → 0; `COMMIT` | same UPDATE *waits*, then re-checks WHERE on the new row → **UPDATE 0** (no seat left, never negative) |

**G2.2 REPEATABLE READ.** It runs the same steps. B's `UPDATE` waits, and after A's COMMIT it
gets **ERROR: could not serialize access due to concurrent update**. In REPEATABLE READ a
transaction may not change a row that someone else changed after its snapshot. B's 14 was
computed from a stale 15. B rolls back and retries: the new snapshot reads 14 and writes 13.

**G2.3 Deadlock.** Two sessions hold seats CCS-A1 and CCS-A2 in opposite order. A locks A1 and B
locks A2. A then wants A2 and waits; B wants A1 and gets **ERROR: deadlock detected** (*Process …
waits for ShareLock on transaction …*) after `deadlock_timeout` (1 s). A continues. **Fix:**
`hold_seats` locks seats sorted by seat_id, so B (asking A2, A1) waits for A1 and holds nothing.
After A's COMMIT, B gets *seat CCS-A2 of performance 123 is HELD by booking 670, cannot hold it
for booking 671*. The rule is reported, and there is no deadlock.

**G2.4 Write skew (BR5).** Each session counts the redemptions (1 left) and inserts its own row.
The rows differ, so no row lock conflicts. Our trigger is switched off for parts 1–3 to show the
naive check.

| Isolation | Result |
|-----|---------------|
| READ COMMITTED | both commit → **4 redemptions of a code that allows 3** |
| SERIALIZABLE | B's COMMIT: **ERROR: could not serialize access due to read/write dependencies among transactions** (*Canceled on identification as a pivot*) → 3 |
| REPEATABLE READ | both commit → 4 again: each snapshot lacks the other's row and no row is written twice, so snapshot isolation sees no conflict |
| READ COMMITTED + `trg_promo_redemption_check` | B waits for A's `FOR UPDATE` lock on the promo row, then counts again → *promo code CCPROMO has been redeemed 3 of 3 times* → 3 |

| Experiment | Anomaly | ACID property | Prevented by |
|---|---|-----|-------|
| G2.1 / G2.2 | lost update | **I**solation (and **C**onsistency of the balance) | row lock (FOR UPDATE), atomic UPDATE … WHERE, or REPEATABLE READ / SERIALIZABLE (+ retry) |
| G2.3 | deadlock (not an anomaly; one transaction aborted) | **A**tomicity (the victim is rolled back completely) | consistent lock order |
| G2.4 | write skew | **C**onsistency of the invariant | SERIALIZABLE only (SSI), or an explicit lock on a common row (our trigger) |

# 12. Security

Seven NOLOGIN group roles and two login users: `demo_clerk` ∈ box_office_clerk and `demo_door` ∈
door_staff, each mapped to a staff member of venue 1. PUBLIC has no rights in the schema (`REVOKE`
on schema, tables, sequences, routines, and default privileges). The matrix is printed by
`tools/privilege_matrix.sql`. S I U D = select, insert, update, delete; lower case = some columns
only; X = execute.

| Object | admin | clerk | door | planner | finance | marketing | auditor |
|-------|--|---|--|---|--|----|--|
| venue, hall, section, seat | SIUD | S | S | SIUD | S | S¹ | S |
| ticket_category, event, concert, theatre_play, film_screening | SIUD | S | S² | SIUD | S | S | S |
| performance | SIUD | S | S | SIuD³ | S | S | S |
| price_list | SIUD | S | – | SIuD | S | S | S |
| seat_status, seat_status_history | SIUD | S / – | – | S | S | – | S |
| customer | SIUD | SIu | s | – | S | S | S |
| booking, booking_line | SIUD | S | S (RLS) | – | S | S | S |
| payment / refund | SIUD | S / – | – | – | S | – | S |
| promo_code, promo_redemption | SIUD | S | – | – | S | S | S |
| check_in | SIUD | – | S (RLS) | – | S | – | S |
| organizer | SIUD | – | – | – | Su⁴ | – | s⁵ |
| staff, usher_assignment | SIUD | – | – | S, SIUD | S | – | S |
| audit_log | SIUD | – | – | – | S | – | S (RLS) |
| views | all | seat_availability, open_bookings, booking_balance | – | seat_availability, organizer_directory | all | monthly_sales, seat_availability, organizer_directory, promo view SIU | all |
| seat_map, booking_total, promo_uses_left | X | X | X | X | X | X | X |
| create_booking, hold_seats, apply_promo, confirm_booking, cancel_booking, move_booking, record_payment | X | X | – | – | – | – | – |
| check_in_ticket / record_refund / create_seat_map, block_seats, unblock_seats | X | – | X / – / – | – / – / X | – / X / – | – | – |

¹ venue and hall only · ² event only · ³ UPDATE on event_id, hall_id,
starts_at, ends_at — not `seats_remaining` · ⁴ UPDATE on the four contract columns · ⁵ every
column except commission_rate and contract_fee.

**Clerk-like roles never write balance tables.** `seat_status` and `performance.seats_remaining`
change only through the procedures. Those are **SECURITY DEFINER**, owned by `ticket_admin`, with
**`SET search_path = ticket, pg_temp`**. Such a routine runs with its owner's rights. If it
resolved names through the caller's search_path, a caller could create `pg_temp.seat_status` or a
function with the same name as one we call, and run their own object with the owner's rights.
The fixed path resolves every name in `ticket` first and puts `pg_temp` last.
**BR12:** only finance and admin read the two columns; others use `v_organizer_directory` or
column grants. **Auditor:** SELECT on every table and view (organizer without the two columns),
no write, no procedure. **RLS (bonus):** door staff see bookings, lines and check-ins of their own
venue only; `check_in_ticket` refuses another venue. `sql/21_security_tests.sql` runs 38 actions
with SET ROLE (each role allowed + denied, e.g. *permission denied for table seat_status*) —
38 PASS.

# 13. Tests and bonus features

`sql/20_tests.sql` runs everything in one transaction that is rolled back, using its own test halls
and performances. It has 54 PASS, 0 FAIL: all 12 business rules, positive flows (V1 full booking
incl. promo, payment and check-in by `demo_door`; V2 box-office sale by `demo_clerk`), G1 rollback
demonstrations, and bonus checks. **Bonus features:**

* row-level security for door staff (+3)
* exclusion constraint `performance_no_overlap_ex` (btree_gist; same hall, 30-min changeover;
  test rejects an overlap) (+2)
* window analytics `sql/11_window_analytics.sql`: daily tickets per event, 7-day moving average
  over a date RANGE frame, cumulative share of capacity (+1)

# 14. Known limitations

* The seed inserts rows directly (through the triggers), not by calling the procedures, so
  procedure-only checks (check-in window, clerk venue) are verified by `check_seed.sql` instead.
* Times use `now()` = transaction start. A booking hold cannot be extended, and nothing expires
  holds automatically: `expire_holds()` must be scheduled (e.g. pg_cron), which is not set up.
* An administrator who is not a staff member checks in on behalf of the venue's first door-staff
  member.
* `caller()` relies on the `role` setting. A login user that is not in `staff` cannot sell at the
  box office.
* New price lists (INSERT) are not audited, only changes and deletions (BR11 says "changes").
* The auditor/BR12 conflict is solved in favour of BR12 (§2).
* Roles are server-wide: `00_reset.sql` keeps a role that another database still uses.
* The performance data is synthetic (BLOCK/UNBLOCK pairs).

# 15. Use of AI tools

**Gemini** was used to read the project rules and plan the milestones. **Claude** (Anthropic) was
used, step by step at the author's request, to write the SQL scripts, the data generator, the
test, experiment and measurement scripts, the documents and this report, and to produce the demo
video: it built the database and ran both test files in pgAdmin 4 on PostgreSQL 17 on the
author's computer and recorded the screen (no narration). Every script was run on PostgreSQL 16: build, 48 data checks, 21 query counts,
54 + 38 tests, measurements, and both sessions of every experiment. The results in this report are
copied from those runs. The author directed the work and is responsible for the submission.
