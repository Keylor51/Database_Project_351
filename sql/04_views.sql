-- 04_views.sql — the five required views and one updatable view WITH CHECK OPTION.
--
-- Definitions used everywhere in this project:
--   * a ticket is SOLD when its booking is CONFIRMED or CHECKED_IN;
--   * ticket revenue of a booking = subtotal - discount (line prices after the promo discount,
--     without service fee and VAT); the total also contains the service fee and the VAT (BR9).

SET search_path = ticket;

-- Seat map summary per performance: capacity, held, sold, blocked, available,
-- and an almost-sold-out flag when at least 90 % of the seats are SOLD.
CREATE VIEW v_seat_availability AS
SELECT p.performance_id,
       e.title                                            AS event_title,
       e.kind                                             AS event_kind,
       v.city,
       v.name                                             AS venue,
       h.name                                             AS hall,
       p.starts_at,
       count(*)                                           AS capacity,
       count(*) FILTER (WHERE ss.status = 'HELD')         AS held,
       count(*) FILTER (WHERE ss.status = 'SOLD')         AS sold,
       count(*) FILTER (WHERE ss.status = 'BLOCKED')      AS blocked,
       count(*) FILTER (WHERE ss.status = 'AVAILABLE')    AS available,
       round(100.0 * count(*) FILTER (WHERE ss.status = 'SOLD') / count(*), 1) AS sold_pct,
       count(*) FILTER (WHERE ss.status = 'SOLD') >= 0.9 * count(*)            AS almost_sold_out
FROM performance p
JOIN event e        ON e.event_id = p.event_id
JOIN hall h         ON h.hall_id = p.hall_id
JOIN venue v        ON v.venue_id = h.venue_id
JOIN seat_status ss ON ss.performance_id = p.performance_id
GROUP BY p.performance_id, e.title, e.kind, v.city, v.name, h.name, p.starts_at;

-- HELD and CONFIRMED bookings of performances that have not started yet.
CREATE VIEW v_open_bookings AS
SELECT b.booking_id,
       b.status,
       b.channel,
       c.customer_id,
       c.full_name                                         AS customer,
       c.email,
       p.performance_id,
       e.title                                             AS event_title,
       p.starts_at,
       b.held_at,
       b.confirmed_at,
       (SELECT count(*) FROM booking_line l WHERE l.booking_id = b.booking_id) AS tickets,
       b.total
FROM booking b
JOIN customer c    ON c.customer_id = b.customer_id
JOIN performance p ON p.performance_id = b.performance_id
JOIN event e       ON e.event_id = p.event_id
WHERE b.status IN ('HELD', 'CONFIRMED')
  AND p.starts_at > now();

-- Sales per calendar month of the confirmation (sold bookings only).
CREATE VIEW v_monthly_sales AS
SELECT date_trunc('month', b.confirmed_at)::date            AS month,
       count(*)                                             AS bookings,
       sum(l.tickets)                                       AS tickets,
       sum(b.subtotal - b.discount)                         AS ticket_revenue,
       sum(b.service_fee)                                   AS service_fees,
       sum(b.vat)                                           AS vat,
       sum(b.total)                                         AS gross_total
FROM booking b
JOIN (SELECT booking_id, count(*) AS tickets FROM booking_line GROUP BY booking_id) l
  ON l.booking_id = b.booking_id
WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
GROUP BY date_trunc('month', b.confirmed_at);

-- Money per booking. Payments and refunds are aggregated separately (no join fan-out).
-- outstanding = what the customer still owes; nothing is owed on EXPIRED / CANCELLED bookings.
CREATE VIEW v_booking_balance AS
SELECT b.booking_id,
       b.customer_id,
       b.performance_id,
       b.status,
       b.total,
       coalesce(pay.paid, 0)                                AS paid,
       coalesce(ref.refunded, 0)                            AS refunded,
       coalesce(pay.paid, 0) - coalesce(ref.refunded, 0)    AS net_paid,
       CASE WHEN b.status IN ('EXPIRED', 'CANCELLED') THEN 0
            ELSE b.total - coalesce(pay.paid, 0) END        AS outstanding
FROM booking b
LEFT JOIN (SELECT booking_id, sum(amount) AS paid FROM payment GROUP BY booking_id) pay
       ON pay.booking_id = b.booking_id
LEFT JOIN (SELECT booking_id, sum(amount) AS refunded FROM refund GROUP BY booking_id) ref
       ON ref.booking_id = b.booking_id;

-- Organizer data WITHOUT the confidential contract terms (BR12): no commission_rate, no contract_fee.
-- Roles other than finance_officer and ticket_admin read organizers only through this view.
CREATE VIEW v_organizer_directory AS
SELECT o.organizer_id,
       o.name,
       o.kind,
       o.email,
       o.phone,
       o.city,
       o.contract_start,
       o.contract_end,
       (SELECT count(*) FROM event e WHERE e.organizer_id = o.organizer_id) AS events
FROM organizer o;

-- Audit log for the auditor: BR12 also covers old/new contract terms written to the audit log,
-- so the confidential keys are removed from organizer rows (who, when and which organizer stay).
CREATE VIEW v_audit_log AS
SELECT audit_id, table_name, operation, row_key,
       CASE WHEN table_name = 'organizer' THEN old_value - 'commission_rate' - 'contract_fee' ELSE old_value END AS old_value,
       CASE WHEN table_name = 'organizer' THEN new_value - 'commission_rate' - 'contract_fee' ELSE new_value END AS new_value,
       changed_by, changed_at
FROM audit_log;

-- Updatable view WITH CHECK OPTION for the marketing officers: they manage promo codes, but may
-- only create or change codes with a discount of at most 30 %. A bigger discount needs an
-- administrator working on the table itself. The view is simple (one table, no aggregates),
-- so PostgreSQL makes it automatically updatable; WITH CHECK OPTION rejects every INSERT or
-- UPDATE whose new row would not be visible through the view (sql/08_view_demo.sql shows it).
CREATE VIEW v_marketing_promo_codes AS
SELECT promo_code_id, code, discount_pct, valid_from, valid_to, max_redemptions
FROM promo_code
WHERE discount_pct <= 30
WITH CHECK OPTION;
