# ER diagram v1 — notes

Diagram: `docs/ER.pdf` (source `docs/er/make_er.py` → `docs/er/ER.dot`, rendered with Graphviz:
`python3 docs/er/make_er.py && dot -Tpdf docs/er/ER.dot -o docs/ER.pdf`).

## Entity types (20)

| # | Entity | Key | Kind |
|---|---|---|---|
| 1 | ORGANIZER | organizer_id | strong; commission_rate*, contract_fee* confidential |
| 2 | VENUE | venue_id | strong |
| 3 | HALL | hall_id | strong (also unique: venue + name) |
| 4 | SECTION | section_id | strong (also unique: hall + name) |
| 5 | TICKET_CATEGORY | category_id | strong (code VIP/CAT1/CAT2/CAT3 unique) |
| 6 | **SEAT** | partial key (row_label, seat_no) + owner SECTION | **weak** |
| 7 | EVENT | event_id | supertype |
| 8 | CONCERT | event_id (inherited) | subtype |
| 9 | THEATRE_PLAY | event_id (inherited) | subtype |
| 10 | FILM_SCREENING | event_id (inherited) | subtype |
| 11 | PERFORMANCE | performance_id | strong; {seats_remaining} maintained |
| 12 | CUSTOMER | customer_id | strong (email unique) |
| 13 | BOOKING | booking_id | strong; amounts maintained by trigger |
| 14 | **BOOKING_LINE** | partial key line_no + owner BOOKING | **weak** |
| 15 | PROMO_CODE | promo_code_id | strong (code unique, case-insensitive) |
| 16 | PAYMENT | payment_id | strong |
| 17 | REFUND | refund_id | strong |
| 18 | STAFF | staff_id | strong |
| 19 | SEAT_STATUS_HISTORY | history_id | strong (insert-only log) |
| 20 | AUDIT_LOG | audit_id | strong (generic log, no relationships) |

## Relationship types — cardinality and participation

"Total" means every instance of that entity takes part (double line in the diagram).

| Relationship | Between (cardinality) | Participation | Attributes |
|---|---|---|---|
| ORGANIZES | ORGANIZER 1 : N EVENT | event total, organizer partial | |
| HAS_HALL | VENUE 1 : N HALL | both total (a venue has ≥ 1 hall) | |
| HAS_SECTION | HALL 1 : N SECTION | both total | |
| **HAS_SEAT** (identifying) | SECTION 1 : N SEAT | both total | |
| IN_CATEGORY | TICKET_CATEGORY 1 : N SECTION | section total, category partial | |
| OF_EVENT | EVENT 1 : N PERFORMANCE | performance total, event partial (not yet scheduled) | |
| HELD_IN | HALL 1 : N PERFORMANCE | performance total, hall partial | |
| **PRICE_LIST** | PERFORMANCE M : N TICKET_CATEGORY | performance total, category partial | **price** |
| SEAT_STATUS | PERFORMANCE M : N SEAT | performance total, seat partial | status, booking_ref, updated_at |
| HISTORY_OF | PERFORMANCE 1 : N SEAT_STATUS_HISTORY | both total | |
| CHANGE_OF | SEAT 1 : N SEAT_STATUS_HISTORY | history total, seat partial | |
| CAUSED_BY | BOOKING 1 : N SEAT_STATUS_HISTORY | both partial (blocks have no booking) | |
| PLACES | CUSTOMER 1 : N BOOKING | booking total, customer partial | |
| BOOKED_FOR | PERFORMANCE 1 : N BOOKING | booking total, performance partial | |
| SOLD_BY | STAFF 1 : N BOOKING | both partial (online bookings have no clerk) | |
| **HAS_LINE** (identifying) | BOOKING 1 : N BOOKING_LINE | line total; booking partial in the DB, total for CONFIRMED (BR2) | |
| TICKET_FOR | SEAT 1 : N BOOKING_LINE | line total, seat partial | |
| REDEEMS | PROMO_CODE 1 : N BOOKING | both partial; a booking uses ≤ 1 code | redeemed_at |
| PAID_BY | BOOKING 1 : N PAYMENT | payment total, booking partial | |
| REFUNDED_BY | BOOKING 1 : N REFUND | refund total, booking partial | |
| CHECKS_IN | STAFF 1 : N BOOKING_LINE | both partial; a line is checked in at most once | gate, checked_in_at |
| WORKS_AT | VENUE 1 : N STAFF | both partial (head-office staff have no venue) | |
| **SUPERVISES** (recursive) | STAFF (supervisor) 1 : N STAFF (subordinate) | both partial (the general manager has no supervisor) | |
| **USHER_ASSIGNMENT** | STAFF M : N PERFORMANCE | both partial | **section** |

## Required modelling cases

* **Weak entities.** SEAT is identified within its SECTION by (row_label, seat_no). BOOKING_LINE is
  identified within its BOOKING by line_no. Both have total participation in their identifying
  relationship (double diamond). In the implementation, SEAT also gets a surrogate `seat_id`,
  because the required procedures take `seat_ids integer[]`. The natural key
  (section_id, row_label, seat_no) stays UNIQUE.
* **M:N with attributes.** PRICE_LIST (PERFORMANCE–TICKET_CATEGORY, attribute price) and
  USHER_ASSIGNMENT (STAFF–PERFORMANCE, attribute section). SEAT_STATUS is a third one (status of each
  seat per performance).
* **Recursive.** SUPERVISES on STAFF, with roles supervisor (1) and subordinate (N).
* **Specialization.** EVENT → {CONCERT, THEATRE_PLAY, FILM_SCREENING}, **disjoint and total**: every
  event is exactly one kind, given by the discriminator attribute `kind`.

## Specialization decision

**Chosen: supertype table `event` + one table per subtype** (`concert`, `theatre_play`,
`film_screening`, each with PK = FK `event_id`), plus the discriminator `event.kind`.

| | Supertype + subtype tables (chosen) | One table with nullable columns |
|---|---|---|
| Subtype attributes NOT NULL | Yes, e.g. `concert.artist NOT NULL` | Only with a CHECK per kind: `(kind='CONCERT') = (artist IS NOT NULL) AND …` |
| Meaningless NULLs | None | 8 columns, at least 6 NULL on every row |
| Subtype-only constraints | Simple column CHECKs (`age_limit BETWEEN 0 AND 18`) | Conditional CHECKs mixing kinds |
| Disjointness | `UNIQUE(event_id, kind)` on `event` + FK `(event_id, kind)` from each subtype with `CHECK (kind = 'CONCERT')` etc. | Automatic (one row) |
| Totality (every event has a subtype row) | Needs a deferred constraint trigger, or the insert procedure | Automatic |
| Queries over all events | Only `event` (title, organizer, kind); subtype details need one LEFT JOIN | One table, no join |
| Adding a new kind | New table, no change to existing rows | ALTER TABLE adds more NULL columns |

The project's queries (e.g. Q1, Q5, Q13 per event kind, Q18) mostly need only the supertype
columns, so the join cost is small. The subtype tables give clean, enforceable constraints
(NOT NULL, CHECK) on the kind-specific data, which matter more for this course's grading of
integrity. Disjointness is made declarative with the `(event_id, kind)` composite FK. Totality is
the price we pay, and we handle it with a deferred constraint trigger.
