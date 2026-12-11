# Part B — Normalization (Milestone 1: B2 and B3)

Both parts are checked on PostgreSQL 16 with the scripts in `docs/normalization/`
(`b2_check.sql`, `b3_check.sql`). They create their own schemas (`m1_b2`, `m1_b3`) and are not
part of `build.sh`.

---

## B2 — Normalizing the legacy export

```
legacy_sales(order_no, order_date, customer_email, customer_name, customer_city,
             performance_code, performance_start, event_code, event_title,
             organizer_name, hall_code, venue_city, seats, category_code,
             list_price, paid_price)
```

Functional dependencies given (F):

| # | FD |
|---|---|
| f1 | order_no → order_date, customer_email, performance_code |
| f2 | customer_email → customer_name, customer_city |
| f3 | performance_code → performance_start, event_code, hall_code |
| f4 | event_code → event_title, organizer_name |
| f5 | hall_code → venue_city |
| f6 | category_code → list_price |
| f7 | order_no, seat_code → category_code, paid_price |

### B2.1 Why the table is not in 1NF, and the fix

1NF requires every attribute value to be atomic (single-valued). `seats` holds a list such as
`"PAR-C12, PAR-C13, PAR-C14"`, a repeating group inside one cell. You cannot put a key, a
foreign key or a constraint on one seat, and "which order holds seat PAR-C13?" needs string
parsing.

**Fix:** replace `seats` by the atomic attribute `seat_code` and store one row per seat (the
order-line data is repeated for each seat of the line). In SQL this is
`unnest(string_to_array(seats, ','))` (see `b2_check.sql`, step 1). The 1NF relation is:

```
R(order_no, order_date, customer_email, customer_name, customer_city,
  performance_code, performance_start, event_code, event_title, organizer_name,
  hall_code, venue_city, seat_code, category_code, list_price, paid_price)      -- 16 attributes
```

### B2.2 Candidate keys (attribute closures)

**Step 1 — attributes that must be in every key.** An attribute that never appears on the
right-hand side of any FD can only be obtained by being in the key itself. `order_no` and
`seat_code` appear on no right-hand side, so **every candidate key contains {order_no, seat_code}**.

**Step 2 — closure of {order_no, seat_code}:**

| Step | FD used | Closure so far |
|---|---|---|
| start | — | order_no, seat_code |
| 1 | f7 | + category_code, paid_price |
| 2 | f1 | + order_date, customer_email, performance_code |
| 3 | f2 | + customer_name, customer_city |
| 4 | f3 | + performance_start, event_code, hall_code |
| 5 | f4 | + event_title, organizer_name |
| 6 | f5 | + venue_city |
| 7 | f6 | + list_price |

{order_no, seat_code}⁺ = all 16 attributes, so it is a superkey.

**Step 3 — minimality:**
* {order_no}⁺ = {order_no, order_date, customer_email, performance_code, customer_name,
  customer_city, performance_start, event_code, hall_code, event_title, organizer_name,
  venue_city}. It lacks seat_code, category_code, paid_price and list_price, so it is not a key.
* {seat_code}⁺ = {seat_code}. Not a key.

**Result:** {order_no, seat_code} is the **only candidate key** (any other key would have to
contain it, and then would not be minimal). Prime attributes: order_no, seat_code. All 14 others
are non-prime.

Note: {performance_code, seat_code} is **not** a key. The old system also kept cancelled orders,
so the same seat of the same performance appears in several rows (sample: PAR-C12 of P-HAM-0315
appears in O-1003 and O-1004).

### B2.3 1NF → 2NF

2NF forbids a non-prime attribute depending on a **proper subset** of a candidate key.

**Violating dependency: f1, order_no → order_date, customer_email, performance_code**
(and, through f2–f5, everything that follows from them). order_no is only half of the key.
seat_code alone determines nothing, so it causes no partial dependency.

Decompose on {order_no}⁺:

```
R1(order_no, order_date, customer_email, customer_name, customer_city,
   performance_code, performance_start, event_code, event_title, organizer_name,
   hall_code, venue_city)                                    key: order_no
R2(order_no, seat_code, category_code, list_price, paid_price)   key: (order_no, seat_code)
```

* R1 has a single-attribute key, so it cannot have a partial dependency. It is in 2NF.
* In R2, category_code and paid_price depend on the whole key (f7), and list_price depends on
  category_code (not on a part of the key). It is in 2NF.

### B2.4 2NF → 3NF

3NF forbids a non-prime attribute depending transitively on a key, i.e. for every non-trivial
X → A, X must be a superkey or A must be prime.

Violating dependencies:
* In R1: **f2, customer_email → customer_name, customer_city** (customer_email is not a key of R1).
* In R1: **f3, performance_code → performance_start, event_code, hall_code**.
* In R1: **f4, event_code → event_title, organizer_name** and **f5, hall_code → venue_city**.
* In R2: **f6, category_code → list_price** (category_code is not a key of R2).

Decompose on each violating FD (split off X⁺ with key X, keep X as a foreign key):

| Relation | Key | FDs inside |
|---|---|---|
| CUSTOMER(customer_email, customer_name, customer_city) | customer_email | f2 |
| EVENT(event_code, event_title, organizer_name) | event_code | f4 |
| HALL(hall_code, venue_city) | hall_code | f5 |
| PERFORMANCE(performance_code, performance_start, event_code → EVENT, hall_code → HALL) | performance_code | f3 |
| SALES_ORDER(order_no, order_date, customer_email → CUSTOMER, performance_code → PERFORMANCE) | order_no | f1 |
| CATEGORY(category_code, list_price) | category_code | f6 |
| ORDER_SEAT(order_no → SALES_ORDER, seat_code, category_code → CATEGORY, paid_price) | (order_no, seat_code) | f7 |

Every relation is now in 3NF: in each one, the left-hand side of every FD is the key of that relation.

### B2.5 3NF → BCNF

BCNF requires that for every non-trivial X → Y, X is a superkey. In every relation above the only
determinant is the relation's key (see the last column), so **all seven relations are in BCNF**.
No further split is needed. The 3NF result from B2.4 is already BCNF, because no relation has
two overlapping candidate keys.

### B2.6 Lossless join and dependency preservation

**Lossless (argument).** Each split replaced a relation S by S₁ = X⁺ and S₂ = S − (X⁺ − X), using an
FD X → (X⁺ − X) of F. The common attributes of S₁ and S₂ are exactly X, and X is a key of S₁. By
the lossless-join test (R₁ ∩ R₂ → R₁ or R₁ ∩ R₂ → R₂), every binary split is lossless. A sequence
of lossless binary splits is lossless. Common attributes per split: order_no (R1/R2),
customer_email, performance_code, event_code, hall_code, category_code.

**Lossless (check on sample data).** `b2_check.sql` loads 9 legacy rows (17 seats, including a
cancelled order that reuses a seat), fills the seven tables with `SELECT DISTINCT` projections,
joins them back and compares with the 1NF table using `EXCEPT ALL` in both directions:

```
Lossless check (expected 0 rows):
 side | order_no | ... | paid_price
------+----------+-----+-----------
(0 rows)
```

No missing and no spurious rows. The projections load without any primary-key error, which also
shows that the given FDs hold on the sample (step 2 of the script tests each FD directly, with
0 violations).

**Dependency preservation.** Every FD of F lies completely inside one relation, so the union of the
projected FDs implies F (it contains F):

| FD | Checked inside |
|---|---|
| f1 order_no → order_date, customer_email, performance_code | SALES_ORDER (PK) |
| f2 customer_email → customer_name, customer_city | CUSTOMER (PK) |
| f3 performance_code → performance_start, event_code, hall_code | PERFORMANCE (PK) |
| f4 event_code → event_title, organizer_name | EVENT (PK) |
| f5 hall_code → venue_city | HALL (PK) |
| f6 category_code → list_price | CATEGORY (PK) |
| f7 order_no, seat_code → category_code, paid_price | ORDER_SEAT (PK) |

Each FD is enforced by a primary key, with no join and no trigger.

### B2.7 Extra question

**Why category_code → list_price no longer holds in our schema.** In the old system every category
had one fixed price for the whole season. In Ladin Tickets, *every performance has its own price
list* (one price for each ticket category used in its hall). The price is an attribute of the M:N
relationship PERFORMANCE–TICKET_CATEGORY (`price_list`, key (performance_id, category_id)), so the
correct FD is **(performance, category) → price**. The same CAT1 can cost 650.00 at one performance
and 720.00 at another (premiere, weekend, a different hall). `b2_check.sql` step 5 shows such a
price list, where CAT1 has 2 distinct prices. So list_price cannot be stored in the category table.

**Why paid_price must still be stored on every ticket.** Even though the list price can be looked up
in the performance's price list, it cannot be *recomputed* reliably:

* **BR4:** a booking line stores the ticket price at the time of booking, and later changes to the
  price list never change existing bookings. If we only stored a reference to the price list, an
  update of a price (which BR11 explicitly allows and audits) would silently rewrite the price of
  every ticket already sold, and the booking totals, payments and refunds would no longer agree.
* **BR5 (and BR9):** the amount actually charged also depends on the promo code used at that moment
  (its percentage, its validity period) plus the per-ticket service fee and VAT. A promo code can
  later expire or reach `max_redemptions`, so the discount that applied at booking time cannot be
  derived again from today's data.
* Historical correctness: legacy rows show the same seat at the same performance with different
  paid prices (O-1003 650.00, O-1004 585.00 with a discount). The paid price is a fact about the sale,
  not about the seat or the category.

Therefore `booking_line.unit_price` (paid_price) is a **stored historical fact, not redundant
derived data**. It depends only on the key of the line (booking_id, line_no), so storing it does
not break BCNF.

---

## B3 — A 3NF-but-not-BCNF case: usher_assignment

```
usher_assignment(performance_code, section_code, usher_id)
```

### FDs

* **F1:** performance_code, section_code → usher_id. For a given performance and section there is
  exactly one usher.
* **F2:** usher_id → section_code. Each usher always works in the same section.

### Candidate keys

performance_code appears on no right-hand side, so every key contains performance_code. {performance_code}⁺ = {performance_code}, which is not a key.

* {performance_code, section_code}⁺ = {performance_code, section_code, usher_id} (F1). **Key.**
* {performance_code, usher_id}⁺ = {performance_code, usher_id, section_code} (F2). **Key.**
* {section_code, usher_id}⁺ = {section_code, usher_id}. It lacks performance_code, so it is not a key.

Candidate keys: **{performance_code, section_code}** and **{performance_code, usher_id}**. All three
attributes are prime.

### In 3NF

3NF: for every non-trivial X → A, X is a superkey **or A is prime**.
* F1: X = {performance_code, section_code} is a key. OK.
* F2: X = {usher_id} is not a superkey, but A = section_code is **prime** (part of the first key). OK.

So the relation **is in 3NF**.

### Not in BCNF

BCNF: every determinant must be a superkey. **F2 violates BCNF**: usher_id is not a superkey
({usher_id}⁺ = {usher_id, section_code}).

The consequence is redundancy: "usher 7 works in STALLS" is repeated for every performance usher 7
works. The table can also store usher 7 in STALLS at one performance and in BALCONY at another,
because no key forbids it. `b3_check.sql` (a) inserts exactly that and PostgreSQL accepts it.

### Decomposition to BCNF (on F2)

```
USHER(usher_id, section_code)                      key: usher_id                  -- F2
USHER_PERF(performance_code, usher_id → USHER)     key: (performance_code, usher_id)
```

* Both are in BCNF. USHER: the only determinant is its key. USHER_PERF: it is all-key, with no
  non-trivial FD.
* **Lossless:** the common attribute usher_id is the key of USHER. `b3_check.sql` (b) joins the two
  tables back, and `EXCEPT ALL` in both directions returns 0 rows.

### Which FD is no longer enforceable inside one table

**F1, performance_code, section_code → usher_id is lost.** performance_code is only in USHER_PERF
and section_code is only in USHER, so no single table contains all attributes of F1. No primary key
or UNIQUE constraint can express "one usher per section per performance".
`b3_check.sql` (b) inserts a second usher for P1/STALLS, and PostgreSQL accepts it. The decomposition
is lossless but **not dependency-preserving**. This is the textbook trade-off: a dependency-preserving
BCNF decomposition does not always exist, while 3NF can always preserve dependencies.

### What we would do about it

1. **With the BCNF tables:** enforce F1 with a trigger on USHER_PERF (BEFORE INSERT OR UPDATE). Look
   up the new usher's section in USHER, then reject the row if the same performance already has
   another usher in that section. Under concurrency the check needs a lock (e.g. lock the
   performance row `FOR UPDATE`), or two inserts could both pass.
2. **Better when both FDs are real rules: keep the 3NF relation and make both FDs declarative.**
   * F1 is the primary key `(performance_id, section_id)`.
   * The second candidate key gets `UNIQUE (performance_id, staff_id)`.
   * F2 is enforced by an extra table `usher(usher_id PK, section_id)` with
     `UNIQUE (usher_id, section_id)`, and a **composite foreign key**
     `usher_assignment(usher_id, section_id) → usher(usher_id, section_id)`. The section stored in an
     assignment must then be the usher's one section.

   The redundant copy of section_code is now controlled by the FK, so it cannot become inconsistent.
   No trigger is needed, and it is race-free. `b3_check.sql` (c) shows both violations rejected:

```
NOTICE:  PASS: F2 violation rejected (usher 7 works in STALLS)
NOTICE:  PASS: F1 violation rejected (P1/STALLS already has an usher)
```

### What the Ladin schema actually does

F2 holds in the B3 exercise, but it is **not a business rule of Ladin Tickets**. Query 14 asks for
"ushers who have been assigned to every section of a given hall", so an usher does work in
several sections, at different performances. The implemented table is therefore
`usher_assignment(performance_id, section_id, staff_id)` with
`PRIMARY KEY (performance_id, section_id)` (F1: one usher per section of a performance) and
`UNIQUE (performance_id, staff_id)` (an usher covers one section per performance). Its only
non-trivial FDs have a candidate key as determinant, so **it is in BCNF** and no FD is lost.
The section must also belong to the performance's hall. That is checked by the usher-assignment
trigger or procedure, because it crosses two tables.
