# B1 — ER-to-relational mapping

Source: ER diagram v1 (`docs/ER.pdf`, `docs/er_notes.md`). Target: schema `ticket`
(`sql/01_schema.sql`). Notation: PK underlined in the report; here **PK**, *FK → table*, UQ = UNIQUE.

## 1. Rules applied

| ER construct | Rule applied | Where |
|---|---|---|
| Strong entity | One relation; simple attributes become columns; the key becomes the PK. We use a surrogate identity key; every natural key is declared UNIQUE. | venue, hall, ticket_category, section, organizer, event, performance, customer, staff, promo_code, payment, refund, seat_status_history, audit_log |
| **Weak entity** | Relation with PK = owner's PK + partial key; FK to the owner, normally `ON DELETE CASCADE` (the weak entity cannot exist without its owner). | **booking_line**: PK (booking_id, line_no), FK → booking ON DELETE CASCADE. **seat**: see §3, design decision 1 |
| 1:N relationship | FK on the N side; NOT NULL if the N side participates totally. | e.g. performance.event_id NOT NULL (total), booking.clerk_id NULL (partial) |
| 1:N relationship with attributes, partial on both sides | Own relation keyed by the N side, to avoid NULL columns and to count rows. | **promo_redemption** (REDEEMS, PK booking_id), **check_in** (CHECKS_IN, PK (booking_id, line_no)) |
| **M:N relationship** | Own relation; PK = the two FKs; the relationship's attributes become columns. | **price_list** (PERFORMANCE–TICKET_CATEGORY, price), **seat_status** (PERFORMANCE–SEAT, status), **usher_assignment** (STAFF–PERFORMANCE, section) — see §3, design decision 2 |
| Identifying relationship | No relation of its own; it is the FK inside the weak entity's PK. | HAS_LINE, HAS_SEAT |
| **Recursive relationship** (1:N) | FK in the same relation referencing its own PK; the role name becomes the column name. | **staff.supervisor_id** → staff(staff_id) |
| **Specialization** (disjoint, total) | Supertype relation + one relation per subtype; subtype PK = FK to the supertype ("class table"). Discriminator column `kind` in the supertype. | **event** + **concert**, **theatre_play**, **film_screening** — see §3, design decision 3 |
| Derived / maintained attribute | Stored only where a business rule needs it as a balance, kept consistent by trigger and CHECK. | performance.seats_remaining, booking amounts — see §3, design decision 4 |

## 2. Resulting relations (25 tables)

| Relation | PK | Other candidate keys (UNIQUE) | FKs (ON DELETE) |
|---|---|---|---|
| venue | venue_id | name | — |
| hall | hall_id | (venue_id, name) | venue (RESTRICT) |
| ticket_category | category_id | code; rank | — |
| section | section_id | (hall_id, code); (hall_id, name) | hall, ticket_category (RESTRICT) |
| seat | seat_id | (section_id, row_label, seat_no) | section (RESTRICT) |
| organizer | organizer_id | name; email | — |
| event | event_id | (organizer_id, title); (event_id, kind)¹ | organizer (RESTRICT) |
| concert | event_id | — | (event_id, kind) → event (CASCADE) |
| theatre_play | event_id | — | (event_id, kind) → event (CASCADE) |
| film_screening | event_id | — | (event_id, kind) → event (CASCADE) |
| performance | performance_id | (hall_id, starts_at) | event, hall (RESTRICT) |
| price_list | (performance_id, category_id) | — | performance (CASCADE), ticket_category (RESTRICT) |
| customer | customer_id | email | — |
| staff | staff_id | email; login_name | venue (RESTRICT), staff = supervisor (RESTRICT) |
| promo_code | promo_code_id | code | — |
| booking | booking_id | — | customer, performance, staff = clerk (RESTRICT) |
| booking_line | (booking_id, line_no) | (booking_id, seat_id) | booking (CASCADE), seat (RESTRICT) |
| promo_redemption | booking_id | — | booking, promo_code (RESTRICT) |
| seat_status | (performance_id, seat_id) | — | performance (CASCADE), seat, booking (RESTRICT) |
| seat_status_history | history_id | — | (performance_id, seat_id) → seat_status (CASCADE), booking (RESTRICT) |
| payment | payment_id | — | booking, staff (RESTRICT) |
| refund | refund_id | — | booking, staff (RESTRICT) |
| check_in | (booking_id, line_no) | — | booking_line, staff (RESTRICT) |
| usher_assignment | (performance_id, section_id) | (performance_id, staff_id) | performance (CASCADE), section, staff (RESTRICT) |
| audit_log | audit_id | — | — (generic log) |

¹ (event_id, kind) is a superkey, not a minimal key. It is declared UNIQUE only so the subtype
tables can reference it (see design decision 3).

All FKs use `ON UPDATE RESTRICT`, because every referenced key is a surrogate identity value
that is never updated.

**Justification of the non-default ON DELETE actions (BR10):**
* `price_list`, `seat_status`, `seat_status_history` → performance: **CASCADE**. BR10 says that
  deleting a performance without bookings deletes its price list, seat statuses and seat history.
  A performance *with* bookings stays protected, because `booking.performance_id` is RESTRICT
  (and `seat_status.booking_id` / `seat_status_history.booking_id` are RESTRICT too).
* `usher_assignment` → performance: **CASCADE**. Assignments are planning data of that
  performance and mean nothing without it.
* `booking_line` → booking: **CASCADE** (weak entity). In practice bookings are never deleted,
  because payments, history rows and redemptions reference them with RESTRICT.
* `concert` / `theatre_play` / `film_screening` → event: **CASCADE**. The subtype row is the same
  real-world object as the supertype row. An event that has performances is still protected by
  `performance.event_id` RESTRICT.
* Everything else: **RESTRICT** (BR10: referenced venues, halls, seats, events, customers and
  promo codes cannot be deleted). RESTRICT is used instead of NO ACTION so the check is immediate
  and cannot be deferred.

## 3. Design decisions

1. **Seat (weak entity) gets a surrogate key.** By the weak-entity rule its PK would be
   (section_id, row_label, seat_no). We keep exactly that as `UNIQUE (section_id, row_label, seat_no)`
   and add `seat_id` as PK, because the required procedures take `seat_ids integer[]`, and four
   tables reference a seat (seat_status, seat_status_history via seat_status, booking_line). A
   one-column FK is simpler and smaller there. booking_line keeps the pure weak-entity mapping
   (composite PK), as the rules ask for "document + line number".
2. **usher_assignment PK.** The M:N rule gives PK (staff_id, performance_id). The relationship's
   attribute `section` is determined by it, and the reverse also holds: for a performance and a
   section there is exactly one usher. So {performance_id, section_id} and {performance_id, staff_id}
   are both candidate keys. We chose (performance_id, section_id) as PK, because the seat map and
   query 9 look up "who covers this section". The other key is UNIQUE. The ER attribute `section`
   is mapped to an FK to section. That the section belongs to the performance's hall crosses
   tables, so it is checked by the trigger `trg_usher_assignment_check`.
3. **Specialization: class-table mapping with a typed composite FK.** `event` carries the
   discriminator `kind` and `UNIQUE (event_id, kind)`. Each subtype stores a fixed `kind` (DEFAULT
   + CHECK) and references `event (event_id, kind)`. That makes the subtypes **disjoint**
   declaratively: a THEATRE event cannot get a concert row (the FK fails).
   **Totality** (every event has its subtype row) cannot be expressed by a FK. It is checked
   by the deferred constraint trigger `trg_event_subtype`. The comparison with the single-table alternative is
   in `docs/er_notes.md`.
4. **Stored balances.**
   * `performance.seats_remaining` duplicates "number of AVAILABLE rows in seat_status". The
     scenario asks for it as a balance column (BR1, BR6). It is protected by `CHECK (>= 0)` and
     maintained only by trigger 1.
   * booking.subtotal, discount, service_fee, vat and total duplicate data that can be derived
     from the lines and the redemption. They are stored because BR9 defines a stored total that
     payments are compared with, and because the promo code's terms can change later (see B2
     extra question). `CHECK` constraints make `vat` and `total` always consistent with the other
     three amounts. Trigger 3 keeps subtotal, discount and service_fee in line with the lines.
5. **seat_status is the "current seat status" balance table** (BR6). Its row exists for every
   seat of the performance's hall. `booking_id` is set exactly when the seat is HELD or SOLD
   (CHECK). The history references the seat-status row (composite FK), so a history row can only
   exist for a seat that is part of that performance's seat map.
6. **Money** uses the domain `amount_try` (numeric(10,2) ≥ 0). Enum types are used for every
   status and kind. Domains `email_t` and `phone_t` validate the format.
