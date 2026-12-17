-- 11_window_analytics.sql — bonus: window-function analytics (not part of the build, changes nothing).
--   psql -d ladin_tickets -f sql/11_window_analytics.sql
--
-- Daily tickets sold per event (day of the confirmation, Istanbul time), with
--   * the 7-day moving average: tickets of that day and the 6 days before, divided by 7
--     (a RANGE frame over dates, so days without sales count as 0, not as missing rows);
--   * the cumulative share of the event's capacity sold so far: running sum of tickets divided by
--     the number of seats of all performances of the event.
-- Tickets = lines of CONFIRMED and CHECKED_IN bookings (cancelled sales are not counted).

SET search_path = ticket;

WITH daily AS (
    SELECT p.event_id,
           (b.confirmed_at AT TIME ZONE 'Europe/Istanbul')::date AS sale_day,
           count(*) AS tickets
    FROM booking b
    JOIN booking_line l ON l.booking_id = b.booking_id
    JOIN performance p  ON p.performance_id = b.performance_id
    WHERE b.status IN ('CONFIRMED', 'CHECKED_IN')
    GROUP BY p.event_id, (b.confirmed_at AT TIME ZONE 'Europe/Istanbul')::date
), capacity AS (
    SELECT p.event_id, count(*) AS seats
    FROM performance p JOIN seat_status ss ON ss.performance_id = p.performance_id
    GROUP BY p.event_id
)
SELECT e.event_id,
       e.title,
       d.sale_day,
       d.tickets,
       round(sum(d.tickets) OVER last_7_days / 7.0, 2)                         AS moving_avg_7d,
       sum(d.tickets) OVER running                                             AS cumulative_tickets,
       c.seats                                                                 AS capacity,
       round(100.0 * sum(d.tickets) OVER running / c.seats, 1)                 AS cumulative_pct_of_capacity
FROM daily d
JOIN event e    ON e.event_id = d.event_id
JOIN capacity c ON c.event_id = d.event_id
WINDOW last_7_days AS (PARTITION BY d.event_id ORDER BY d.sale_day
                       RANGE BETWEEN INTERVAL '6 days' PRECEDING AND CURRENT ROW),
       running     AS (PARTITION BY d.event_id ORDER BY d.sale_day
                       ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
ORDER BY e.event_id, d.sale_day;
