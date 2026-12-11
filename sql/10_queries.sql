-- 10_queries.sql — the 20 queries of scenario S4 (Ladin Tickets).
-- Each query is one SELECT (CTEs allowed). "Expected rows" = result on the data of sql/06_seed.sql.
--
-- Definitions used in all queries:
--   * a ticket is SOLD when its booking is CONFIRMED or CHECKED_IN (EXPIRED / CANCELLED are not sales);
--   * ticket revenue of a booking = subtotal - discount (line prices after the promo discount,
--     without the service fee and VAT); a booking belongs to one performance, so to one event/hall;
--   * a booking was confirmed when confirmed_at IS NOT NULL (also if it was cancelled later).

SET search_path = ticket;

-- Q1. Every event with its number of performances, tickets sold and ticket revenue
--     (CONFIRMED and CHECKED_IN bookings only). Events without sales show 0.
--     Performances, tickets and revenue are aggregated separately to avoid join fan-out.
-- Expected rows: 40
WITH perf AS (
    SELECT event_id, count(*) AS performances
    FROM performance
    GROUP BY event_id
), tickets AS (
    SELECT p.event_id, count(*) AS tickets_sold
    FROM booking b
    JOIN performance p  ON p.performance_id = b.performance_id
    JOIN booking_line l ON l.booking_id = b.booking_id
    WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
    GROUP BY p.event_id
), revenue AS (
    SELECT p.event_id, sum(b.subtotal - b.discount) AS ticket_revenue
    FROM booking b
    JOIN performance p ON p.performance_id = b.performance_id
    WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
    GROUP BY p.event_id
)
SELECT e.event_id, e.title, e.kind,
       coalesce(perf.performances, 0)    AS performances,
       coalesce(t.tickets_sold, 0)       AS tickets_sold,
       coalesce(r.ticket_revenue, 0)     AS ticket_revenue
FROM event e
LEFT JOIN perf         ON perf.event_id = e.event_id
LEFT JOIN tickets t    ON t.event_id = e.event_id
LEFT JOIN revenue r    ON r.event_id = e.event_id
ORDER BY ticket_revenue DESC, e.event_id;

-- Q2. Performances whose remaining seats are below 10 % of their hall's capacity,
--     with the event, the venue's city and the organizer.
-- Expected rows: 4
SELECT p.performance_id, e.title AS event_title, v.city, o.name AS organizer,
       p.starts_at, p.seats_remaining, cap.capacity,
       round(100.0 * p.seats_remaining / cap.capacity, 1) AS remaining_pct
FROM performance p
JOIN event e     ON e.event_id = p.event_id
JOIN organizer o ON o.organizer_id = e.organizer_id
JOIN hall h      ON h.hall_id = p.hall_id
JOIN venue v     ON v.venue_id = h.venue_id
JOIN (SELECT sc.hall_id, count(*) AS capacity
      FROM seat s JOIN section sc ON sc.section_id = s.section_id
      GROUP BY sc.hall_id) cap ON cap.hall_id = p.hall_id
WHERE p.seats_remaining < 0.10 * cap.capacity
ORDER BY remaining_pct, p.performance_id;

-- Q3a. Customers who have never had a confirmed booking — LEFT JOIN ... IS NULL.
-- Expected rows: 80
SELECT c.customer_id, c.full_name, c.email, c.city
FROM customer c
LEFT JOIN booking b ON b.customer_id = c.customer_id AND b.confirmed_at IS NOT NULL
WHERE b.booking_id IS NULL
ORDER BY c.customer_id;

-- Q3b. The same with NOT EXISTS (must return the same rows as Q3a).
-- Expected rows: 80
SELECT c.customer_id, c.full_name, c.email, c.city
FROM customer c
WHERE NOT EXISTS (SELECT 1 FROM booking b
                  WHERE b.customer_id = c.customer_id AND b.confirmed_at IS NOT NULL)
ORDER BY c.customer_id;

-- Q4. Net ticket sales per month of 2026 (month of confirmation), with the number of confirmed
--     bookings and the average booking value (average total). Months without sales show 0.
-- Expected rows: 12
SELECT to_char(m.month, 'YYYY-MM')                AS month,
       count(b.booking_id)                         AS confirmed_bookings,
       coalesce(sum(b.subtotal - b.discount), 0)   AS net_ticket_sales,
       round(avg(b.total), 2)                      AS avg_booking_value
FROM generate_series(date '2026-01-01', date '2026-12-01', interval '1 month') AS m(month)
LEFT JOIN booking b
       ON b.status IN ('CONFIRMED', 'CHECKED_IN')
      AND b.confirmed_at >= m.month
      AND b.confirmed_at <  m.month + interval '1 month'
GROUP BY m.month
ORDER BY m.month;

-- Q5. The top 3 events by tickets sold in each city (city of the venue) — window function.
--     RANK keeps ties, so a city can show more than 3 rows when events tie on place 3.
-- Expected rows: 18
WITH city_event AS (
    SELECT v.city, e.event_id, e.title, count(*) AS tickets_sold
    FROM booking b
    JOIN booking_line l ON l.booking_id = b.booking_id
    JOIN performance p  ON p.performance_id = b.performance_id
    JOIN event e        ON e.event_id = p.event_id
    JOIN hall h         ON h.hall_id = p.hall_id
    JOIN venue v        ON v.venue_id = h.venue_id
    WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
    GROUP BY v.city, e.event_id, e.title
), ranked AS (
    SELECT city_event.*,
           rank() OVER (PARTITION BY city ORDER BY tickets_sold DESC) AS place
    FROM city_event
)
SELECT city, place, event_id, title, tickets_sold
FROM ranked
WHERE place <= 3
ORDER BY city, place, event_id;

-- Q6. Box-office clerks whose total sales exceed the average of all box-office clerks
--     (HAVING with a subquery). Sales = totals of their CONFIRMED / CHECKED_IN bookings;
--     the average is taken over all clerks, including clerks without sales.
-- Expected rows: 2
SELECT s.staff_id, s.full_name, v.name AS venue, sum(b.total) AS total_sales
FROM staff s
JOIN venue v   ON v.venue_id = s.venue_id
JOIN booking b ON b.clerk_id = s.staff_id AND b.status IN ('CONFIRMED', 'CHECKED_IN')
WHERE s.job = 'BOX_OFFICE_CLERK'
GROUP BY s.staff_id, s.full_name, v.name
HAVING sum(b.total) > (
    SELECT avg(clerk_total)
    FROM (SELECT s2.staff_id, coalesce(sum(b2.total), 0) AS clerk_total
          FROM staff s2
          LEFT JOIN booking b2 ON b2.clerk_id = s2.staff_id AND b2.status IN ('CONFIRMED', 'CHECKED_IN')
          WHERE s2.job = 'BOX_OFFICE_CLERK'
          GROUP BY s2.staff_id) per_clerk)
ORDER BY total_sales DESC;

-- Q7. Events with no ticket sold in the last 90 days of the data (the 90 days up to the latest
--     confirmation in the database).
-- Expected rows: 27
SELECT e.event_id, e.title, e.kind,
       (SELECT max(b.confirmed_at) FROM booking b JOIN performance p ON p.performance_id = b.performance_id
        WHERE p.event_id = e.event_id AND b.status IN ('CONFIRMED', 'CHECKED_IN')) AS last_sale
FROM event e
WHERE NOT EXISTS (
    SELECT 1
    FROM booking b
    JOIN performance p ON p.performance_id = b.performance_id
    WHERE p.event_id = e.event_id
      AND b.status IN ('CONFIRMED', 'CHECKED_IN')
      AND b.confirmed_at > (SELECT max(confirmed_at) FROM booking) - interval '90 days')
ORDER BY last_sale NULLS FIRST, e.event_id;

-- Q8. Bookings whose stored total differs from the total computed from their lines, promo
--     discount, service fee (10.00 per ticket) and 20 % VAT (BR9) — consistency check.
-- Expected rows: 0
WITH computed AS (
    SELECT b.booking_id, b.total AS stored_total,
           coalesce(sum(l.unit_price), 0)                                   AS lines_total,
           round(coalesce(sum(l.unit_price), 0) * coalesce(pc.discount_pct, 0) / 100, 2) AS discount,
           10.00 * count(l.line_no)                                          AS service_fee
    FROM booking b
    LEFT JOIN booking_line l     ON l.booking_id = b.booking_id
    LEFT JOIN promo_redemption r ON r.booking_id = b.booking_id
    LEFT JOIN promo_code pc      ON pc.promo_code_id = r.promo_code_id
    GROUP BY b.booking_id, b.total, pc.discount_pct
)
SELECT booking_id, stored_total,
       (lines_total - discount + service_fee)
       + round((lines_total - discount + service_fee) * 0.20, 2) AS computed_total
FROM computed
WHERE stored_total <> (lines_total - discount + service_fee)
                      + round((lines_total - discount + service_fee) * 0.20, 2)
ORDER BY booking_id;

-- Q9. Performances in December 2026: sections with at least one SOLD seat vs sections with an
--     assigned usher; only performances that are short of ushers (a section with sold seats
--     but no usher).
-- Expected rows: 1
WITH sold_sections AS (
    SELECT ss.performance_id, s.section_id
    FROM seat_status ss JOIN seat s ON s.seat_id = ss.seat_id
    WHERE ss.status = 'SOLD'
    GROUP BY ss.performance_id, s.section_id
)
SELECT p.performance_id, e.title, p.starts_at,
       (SELECT count(*) FROM sold_sections so WHERE so.performance_id = p.performance_id)      AS sections_with_sold_seats,
       (SELECT count(*) FROM usher_assignment ua WHERE ua.performance_id = p.performance_id)   AS sections_with_usher,
       (SELECT count(*) FROM sold_sections so
        WHERE so.performance_id = p.performance_id
          AND NOT EXISTS (SELECT 1 FROM usher_assignment ua
                          WHERE ua.performance_id = so.performance_id
                            AND ua.section_id = so.section_id))                               AS uncovered_sections
FROM performance p
JOIN event e ON e.event_id = p.event_id
WHERE p.starts_at >= timestamptz '2026-12-01 00:00+03'
  AND p.starts_at <  timestamptz '2027-01-01 00:00+03'
  AND EXISTS (SELECT 1 FROM sold_sections so
              WHERE so.performance_id = p.performance_id
                AND NOT EXISTS (SELECT 1 FROM usher_assignment ua
                                WHERE ua.performance_id = so.performance_id
                                  AND ua.section_id = so.section_id))
ORDER BY p.starts_at;

-- Q10. For each event and ticket category, the cheapest price over all its performances and the
--      difference to the price at the event's first performance (premiere).
-- Expected rows: 131
WITH prices AS (
    SELECT p.event_id, pl.category_id, pl.price,
           first_value(pl.price) OVER (PARTITION BY p.event_id, pl.category_id
                                       ORDER BY p.starts_at, p.performance_id) AS premiere_price
    FROM price_list pl
    JOIN performance p ON p.performance_id = pl.performance_id
)
SELECT e.event_id, e.title, tc.code AS category,
       min(pr.price)                         AS cheapest_price,
       min(pr.premiere_price)                AS premiere_price,
       min(pr.premiere_price) - min(pr.price) AS difference_to_premiere
FROM prices pr
JOIN event e            ON e.event_id = pr.event_id
JOIN ticket_category tc ON tc.category_id = pr.category_id
GROUP BY e.event_id, e.title, tc.code, tc.rank
ORDER BY e.event_id, tc.rank;

-- Q11. Staff with their supervisor's name and their venue's headcount (self-join).
--      Head-office staff (venue NULL) count as one group "Head office".
-- Expected rows: 44
SELECT s.staff_id, s.full_name, s.job,
       coalesce(v.name, 'Head office')        AS works_at,
       sup.full_name                          AS supervisor,
       (SELECT count(*) FROM staff x
        WHERE x.venue_id IS NOT DISTINCT FROM s.venue_id) AS venue_headcount
FROM staff s
LEFT JOIN staff sup ON sup.staff_id = s.supervisor_id
LEFT JOIN venue v   ON v.venue_id = s.venue_id
ORDER BY s.venue_id NULLS FIRST, s.staff_id;

-- Q12. Promo codes that have used more than 80 % of their maximum redemptions
--      (redemptions counted over the redemption rows, BR5).
-- Expected rows: 3
SELECT pc.promo_code_id, pc.code, pc.max_redemptions,
       count(r.booking_id)                                         AS redemptions,
       round(100.0 * count(r.booking_id) / pc.max_redemptions, 1)  AS used_pct
FROM promo_code pc
LEFT JOIN promo_redemption r ON r.promo_code_id = pc.promo_code_id
GROUP BY pc.promo_code_id, pc.code, pc.max_redemptions
HAVING count(r.booking_id) > 0.8 * pc.max_redemptions
ORDER BY used_pct DESC;

-- Q13. Average number of days from booking (confirmation) to performance, per event kind
--      (concert, theatre, cinema) and per quarter of the performance. Sold bookings only.
-- Expected rows: 12
SELECT e.kind,
       extract(quarter FROM p.starts_at)::int                                AS quarter,
       count(*)                                                             AS bookings,
       round(avg(extract(epoch FROM p.starts_at - b.confirmed_at) / 86400)::numeric, 1) AS avg_days_ahead
FROM booking b
JOIN performance p ON p.performance_id = b.performance_id
JOIN event e       ON e.event_id = p.event_id
WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
GROUP BY e.kind, extract(quarter FROM p.starts_at)
ORDER BY e.kind, quarter;

-- Q14. Ushers who have been assigned to every section of a given hall
--      (relational division with NOT EXISTS ... NOT EXISTS). Given hall: hall_id = 1
--      (Ladin Sahne Maslak, Büyük Salon).
-- Expected rows: 2
SELECT s.staff_id, s.full_name
FROM staff s
WHERE s.job = 'USHER'
  AND NOT EXISTS (                       -- there is no section of the hall ...
      SELECT 1 FROM section sc
      WHERE sc.hall_id = 1
        AND NOT EXISTS (                 -- ... where this usher was never assigned
            SELECT 1 FROM usher_assignment ua
            WHERE ua.staff_id = s.staff_id AND ua.section_id = sc.section_id))
ORDER BY s.staff_id;

-- Q15. Cities that have customers but no venue, and cities that have both (EXCEPT, INTERSECT).
-- Expected rows: 13
(SELECT city, 'customers, no venue' AS situation
 FROM (SELECT city FROM customer EXCEPT SELECT city FROM venue) x)
UNION ALL
(SELECT city, 'customers and venue'
 FROM (SELECT city FROM customer INTERSECT SELECT city FROM venue) y)
ORDER BY situation, city;

-- Q16. Ticket revenue per venue and hall, with a subtotal per venue and a grand total (ROLLUP).
--      Halls without sales show 0.
-- Expected rows: 19
SELECT CASE WHEN GROUPING(v.name) = 1 THEN 'GRAND TOTAL' ELSE v.name END                 AS venue,
       CASE WHEN GROUPING(h.name) = 1 AND GROUPING(v.name) = 0 THEN 'venue total' ELSE h.name END AS hall,
       coalesce(sum(b.subtotal - b.discount), 0)                                          AS ticket_revenue
FROM venue v
JOIN hall h             ON h.venue_id = v.venue_id
LEFT JOIN performance p ON p.hall_id = h.hall_id
LEFT JOIN booking b     ON b.performance_id = p.performance_id AND b.status IN ('CONFIRMED', 'CHECKED_IN')
GROUP BY ROLLUP (v.name, h.name)
ORDER BY GROUPING(v.name), v.name, GROUPING(h.name), h.name;

-- Q17. Percentage of tickets sold within the last 7 days before their performance, per month of
--      the performance (time of sale = confirmation of the booking).
-- Expected rows: 12
SELECT to_char(date_trunc('month', p.starts_at), 'YYYY-MM')                    AS month,
       count(*)                                                               AS tickets_sold,
       count(*) FILTER (WHERE p.starts_at - b.confirmed_at <= interval '7 days') AS sold_last_7_days,
       round(100.0 * count(*) FILTER (WHERE p.starts_at - b.confirmed_at <= interval '7 days')
             / count(*), 1)                                                   AS pct_last_7_days
FROM booking b
JOIN booking_line l ON l.booking_id = b.booking_id
JOIN performance p  ON p.performance_id = b.performance_id
WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
GROUP BY date_trunc('month', p.starts_at)
ORDER BY month;

-- Q18. ABC classification of events by ticket revenue in 2026: A = events making the top 80 % of
--      revenue, B = the next 15 %, C = the rest. An event is classified by the cumulative share
--      of the events ranked before it (so the event that crosses 80 % is still A).
-- Expected rows: 40
WITH rev AS (
    SELECT e.event_id, e.title,
           coalesce(sum(b.subtotal - b.discount), 0) AS revenue
    FROM event e
    LEFT JOIN performance p ON p.event_id = e.event_id
                           AND p.starts_at >= timestamptz '2026-01-01 00:00+03'
                           AND p.starts_at <  timestamptz '2027-01-01 00:00+03'
    LEFT JOIN booking b     ON b.performance_id = p.performance_id AND b.status IN ('CONFIRMED', 'CHECKED_IN')
    GROUP BY e.event_id, e.title
), cum AS (
    SELECT rev.*,
           sum(revenue) OVER (ORDER BY revenue DESC, event_id
                              ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) - revenue AS revenue_before,
           sum(revenue) OVER () AS revenue_all
    FROM rev
)
SELECT event_id, title, revenue,
       round(100.0 * (revenue_before + revenue) / revenue_all, 1) AS cumulative_pct,
       CASE WHEN revenue_before < 0.80 * revenue_all THEN 'A'
            WHEN revenue_before < 0.95 * revenue_all THEN 'B'
            ELSE 'C' END                                        AS abc_class
FROM cum
ORDER BY revenue DESC, event_id;

-- Q19. Seat status history of one performance in time order, with the running number of
--      available seats after each change. Performance 22 (a sold-out theatre night).
--      A change adds 1 when a seat becomes AVAILABLE and subtracts 1 when it stops being AVAILABLE.
-- Expected rows: 547
SELECT h.history_id, h.changed_at, h.action, h.seat_id, h.old_status, h.new_status, h.booking_id,
       sum(CASE WHEN h.new_status = 'AVAILABLE' THEN 1 ELSE 0 END
         - CASE WHEN h.old_status = 'AVAILABLE' THEN 1 ELSE 0 END)
           OVER (ORDER BY h.changed_at, h.history_id) AS available_after
FROM seat_status_history h
WHERE h.performance_id = 22
ORDER BY h.changed_at, h.history_id;

-- Q20. Tickets checked in after their performance started, with the minutes late and each
--      customer's total number of late arrivals (window function; every late-checked-in ticket
--      counts as one late arrival).
-- Expected rows: 111
SELECT c.customer_id, c.full_name, ci.booking_id, ci.line_no, e.title, p.starts_at, ci.checked_in_at,
       round(extract(epoch FROM ci.checked_in_at - p.starts_at) / 60)::int AS minutes_late,
       count(*) OVER (PARTITION BY c.customer_id)                          AS customer_late_arrivals
FROM check_in ci
JOIN booking b     ON b.booking_id = ci.booking_id
JOIN customer c    ON c.customer_id = b.customer_id
JOIN performance p ON p.performance_id = b.performance_id
JOIN event e       ON e.event_id = p.event_id
WHERE ci.checked_in_at > p.starts_at
ORDER BY customer_late_arrivals DESC, c.customer_id, ci.checked_in_at;
