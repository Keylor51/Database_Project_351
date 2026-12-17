# Requirements — S4 Event Ticketing (Ladin Tickets)

Schema: `ticket` · PostgreSQL 16/17 · Milestone 1

## 1. Purpose and scope

Ladin Tickets sells tickets for concerts, theatre plays and film screenings at its own and partner
venues in six cities (Istanbul, Ankara, Izmir, Bursa, Antalya, Eskişehir), online and at box offices.
The database stores venues and their seat maps, organizers and their (confidential) contracts,
events and performances with per-performance price lists, the live seat map of every performance
with a full status history, bookings with their tickets, promo codes, payments, refunds, check-ins,
staff with their supervisors, usher assignments, and an audit log.

Out of scope: the web shop and box-office user interfaces, payment-gateway integration, e-mail
delivery of tickets, seat-map graphics.

## 2. Actors and their main tasks

| Actor (database role) | Main tasks |
|---|---|
| **Box-office clerk** (`box_office_clerk`) | Look up performances and the seat map; register a walk-in customer; create a booking, hold seats (10-minute hold), apply a promo code, confirm the booking; record cash/card/gift-voucher payments; move a confirmed booking to another performance of the same event; cancel a booking at the customer's request. Changes seat statuses and `seats_remaining` **only through procedures**. |
| **Door staff** (`door_staff`) | Look up a ticket (booking + line) at the entrance and check it in at a gate; see which tickets of a performance are already checked in. Works only on performances at their own venue (row-level security bonus). |
| **Event planner** (`event_planner`) | Maintain venues, halls, sections, seats and ticket categories; create events (concert / theatre play / film screening) and performances; set price lists; block/unblock seats (e.g. for technical equipment); assign ushers to sections of a performance. |
| **Finance officer** (`finance_officer`) | Read and update organizers' contract terms (commission rate, yearly contract fee); record refunds; reconcile payments, refunds and booking totals; monthly revenue reports. |
| **Marketing officer** (`marketing_officer`) | Create and manage promo codes (discount, validity, maximum redemptions); analyse sales per event, city and month; read customer data for campaigns. Cannot see contract terms. |
| **Administrator** (`ticket_admin`) | Owns the schema; manages organizers, staff, roles and users; can do everything, including reading contract terms. |
| **Auditor** (`auditor`, role only) | Reads all tables, views and the audit log; changes nothing. |
| *Customer* (external) | Books online through the web shop. The web application connects with its own application role and calls the same procedures as a clerk; the customer is not a database role. |

## 3. Data requirements (summary)

* **Venue** (name, city, address, own/partner) has one or more **halls**. A hall has **sections**
  (Stalls, Balcony, Box…); every section belongs to one **ticket category** (VIP, CAT1, CAT2, CAT3).
  A **seat** is identified *within its section* by row and number.
* **Organizer** (production company, concert promoter, film distributor) has a contract with Ladin:
  commission rate on ticket sales, yearly contract fee, contract period. These terms are confidential.
* **Event** (title, organizer, kind) is exactly one of **concert** (artist, genre), **theatre play**
  (playwright, director, age limit) or **film screening** (film title, language, subtitled flag).
* **Performance**: one event, one hall, start and end time, number of seats still available.
  Its **price list** has one price for every ticket category used in its hall.
* **Seat status** of every seat for every performance (AVAILABLE, HELD, SOLD, BLOCKED) and the
  **seat status history** (hold, sale, release, block, unblock) that explains it.
* **Customer** (name, e-mail, phone, city). **Booking**: one customer, one performance, sales
  channel (ONLINE / BOX_OFFICE), the clerk who recorded a box-office sale, status, hold time,
  amounts (subtotal, discount, service fee, VAT, total). **Booking line**: one ticket for one seat,
  identified by booking + line number, with the price at booking time.
* **Promo code** (code, discount %, validity period, max redemptions) and its **redemptions**
  (at most one per booking).
* **Payment** (card, cash, gift voucher), **refund** (possibly several per booking).
* **Check-in** of a ticket: gate, time, door-staff member; at most one per ticket.
* **Staff** (venue or head office, job, supervisor). **Usher assignment**: usher, performance, section.
* **Audit log**: price-list and contract-term changes with old value, new value, user and time.

## 4. Assumptions

1. **Currency and money.** All amounts are in TRY, `numeric(10,2)`. VAT is 20 %; the service fee
   is 10.00 TRY per ticket (BR9). Rounding: half-up to 2 decimals, once per amount.
2. **Booking total.** `subtotal` = sum of line prices; `discount` = round(subtotal × discount% / 100, 2);
   `service_fee` = 10.00 × number of lines; `vat` = round((subtotal − discount + service_fee) × 0.20, 2);
   `total` = subtotal − discount + service_fee + vat. The promo discount applies to ticket prices
   only, never to the service fee.
3. **Time.** All timestamps are `timestamptz`, shown in `Europe/Istanbul`. The data covers
   1 January – 31 December 2026.
4. **Holds.** A booking is created in status HELD; `held_at` is the time of the first hold. It can
   be confirmed only within 10 minutes of `held_at` (BR2). Holds older than 10 minutes are turned
   into EXPIRED by a clean-up call (no background job is required); the seats are released.
5. **One booking = one performance**, one customer. A booking line is one ticket for one seat; its
   ticket category is the category of the seat's section (not stored again).
6. **Channels.** Online bookings have no clerk; box-office bookings always name the clerk who
   recorded the sale (CHECK on channel/clerk).
7. **Payments.** A booking may be paid in one or more payments of any method. Payments are accepted
   for HELD and CONFIRMED bookings; their sum never exceeds the total (BR9).
8. **Refunds** are recorded only for CANCELLED bookings, possibly in several parts; their sum never
   exceeds the sum of payments (BR8).
9. **Cancellation** is possible from HELD or CONFIRMED (BR3), not after check-in.
10. **Check-in** is allowed for a CONFIRMED or CHECKED_IN booking, from 3 hours before the start
    until the end of the performance; late arrivals after the start are allowed and recorded.
11. **Moving a booking** (BR7) is allowed only for CONFIRMED bookings, only to a performance of the
    same event that has not started; seat *i* of the new performance replaces line *i* and must be
    in the same ticket category. Line prices do not change; no extra charge or refund is made.
12. **Seat map.** When a performance is created, a seat-status row (AVAILABLE) is created for every
    seat of its hall, with one history row each. `seats_remaining` = number of AVAILABLE seats
    (HELD, SOLD and BLOCKED seats are not available).
13. **Price list.** A performance's price list has a row for every ticket category used by a
    section of its hall, and no other category.
14. **Staff.** A staff member works at exactly one venue or at the head office (venue = NULL).
    Every staff member except the general manager has a supervisor; nobody supervises themselves.
    Ushers are staff members with job USHER.
15. **Usher assignment.** For a performance, each section of its hall has at most one usher, and an
    usher covers at most one section of a performance. The section must belong to the hall of the
    performance.
16. **Promo codes** are case-insensitive and unique; discount is 1–100 %; a redemption counts at the
    moment the code is applied to a booking (also for bookings that later expire or are cancelled,
    because the redemption row is kept as history).
17. **Organizer contracts.** One current contract per organizer (commission rate 0–30 %, yearly fee
    ≥ 0, contract period); contract history is kept in the audit log.
18. **Confidential data vs. auditor (open question for the lecturer).** BR12 allows only finance
    officers and administrators to read contract terms, while §10 says the auditor reads everything.
    We give BR12 priority: the auditor reads organizer data through `v_organizer_directory`, and
    reads the audit log through a view that masks old/new values of organizer contract changes.
19. **Deletion.** Nothing that is referenced by performances or bookings can be deleted (BR10).
    Customers are never physically deleted (bookings must stay for accounting); a
    performance without bookings can be deleted together with its price list, seat statuses and
    seat history.

## 5. Business rules and where they are enforced

Written for Milestone 1. The implemented objects, with their exact names, are listed in docs/REPORT.md §6. "Trigger 1–4" are the four required triggers.

| # | Rule (short) | Enforced by |
|---|---|---|
| BR1 | One current status per seat per performance; never held/sold twice; `seats_remaining ≥ 0` | **Key**: PK `(performance_id, seat_id)` on the current seat-status table. **CHECK** `seats_remaining >= 0`. **Trigger 1** rejects a transition that is not allowed from the current status (e.g. HELD→HELD, SOLD→HELD). **Procedures** lock the seat rows `FOR UPDATE`. |
| BR2 | Confirm only with ≥ 1 line, hold ≤ 10 min old, every seat HELD by this booking; then seats SOLD | **Procedure** `confirm_booking` (checks, then inserts SALE history rows); **Trigger 2** allows HELD→CONFIRMED only. |
| BR3 | Status flow HELD→CONFIRMED→CHECKED_IN; EXPIRED only from HELD; CANCELLED from HELD/CONFIRMED, both release seats; one check-in per ticket, only for CONFIRMED/CHECKED_IN; first check-in → CHECKED_IN | **Domain/enum** for status; **Trigger 2** (before update of status) with the transition table; release by **procedure/trigger** writing RELEASE history rows; **Key** PK `(booking_id, line_no)` on check-in; **Procedure** `check_in_ticket` checks the status and sets CHECKED_IN on the first check-in. |
| BR4 | Line stores the ticket price at booking time; later price changes never change bookings | **Column** `booking_line.unit_price NOT NULL CHECK (> 0)`; **Trigger 3** fills it from the price list on insert; no FK from line to price list and no cascading update. |
| BR5 | Promo code only within validity, ≤ `max_redemptions` in total (counted over redemption rows); ≤ 1 code per booking | **Key**: PK `booking_id` on the redemption table (≤ 1 per booking); **CHECK** `valid_from < valid_to`, `max_redemptions > 0`; **procedure/trigger** counts redemption rows after locking the promo-code row (`FOR UPDATE`) — no counter column (write-skew experiment). |
| BR6 | Every status change is a history row; current status = latest history row; `seats_remaining` = number of AVAILABLE seats | **Trigger 1** (after insert on `seat_status_history`) updates the current status and `seats_remaining`; **privileges**: clerks cannot update these tables directly (only via SECURITY DEFINER procedures); history is insert-only (no UPDATE/DELETE grants). |
| BR7 | Move confirmed booking to another performance of the same event, same category per line, all or nothing, prices unchanged | **Procedure** `move_booking` in one transaction (checks, savepoint, raises on any failure). |
| BR8 | Refunds in several parts; total refunded ≤ total paid | **CHECK** `amount > 0`; **trigger** on refund insert compares sums (row lock on the booking). |
| BR9 | Total = (Σ lines − discount + 10.00 × tickets) × 1.20; Σ payments ≤ total | **CHECK** on booking (`total = subtotal - discount + service_fee + vat`, all ≥ 0); **Trigger 3** recomputes amounts on line insert/delete; **trigger** on payment insert checks the sum. |
| BR10 | Referenced venue/hall/seat/event/customer/promo code cannot be deleted; deleting a performance without bookings deletes its price list, seat statuses and history | **FK** `ON DELETE RESTRICT` (default for all parent tables); **FK** `ON DELETE CASCADE` from price list, seat status and seat history to performance; FK booking → performance `RESTRICT`. |
| BR11 | Price-list and contract-term changes go to the audit log (old, new, user, time) | **Trigger 4** (after update on price list and organizer) writes `jsonb` old/new values, `current_user`, `now()`. |
| BR12 | Only finance officers and administrators read commission rate and contract fee | **Privileges**: no table-level SELECT on `organizer` for other roles; column-level SELECT grants; other roles use **view** `v_organizer_directory`. |
