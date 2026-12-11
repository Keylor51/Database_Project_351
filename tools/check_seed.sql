-- check_seed.sql — verifies the sample data: minimum volumes and consistency.
-- One SELECT: every row must show PASS.   psql -d ladin_tickets -f tools/check_seed.sql
-- (pgAdmin: open in the Query Tool and press F5.)

WITH
-- seat statuses replayed from the history
latest AS (
    SELECT DISTINCT ON (performance_id, seat_id) performance_id, seat_id, new_status, booking_id
    FROM ticket.seat_status_history
    ORDER BY performance_id, seat_id, changed_at DESC, history_id DESC
),
hist_chain AS (
    SELECT old_status, action,
           lag(new_status) OVER (PARTITION BY performance_id, seat_id ORDER BY changed_at, history_id) AS prev_status
    FROM ticket.seat_status_history
),
line_sum AS (
    SELECT b.booking_id, b.subtotal, b.discount, b.service_fee, b.vat, b.total,
           coalesce(sum(l.unit_price), 0) AS lines_total, count(l.line_no) AS n_lines,
           pc.discount_pct
    FROM ticket.booking b
    LEFT JOIN ticket.booking_line l ON l.booking_id = b.booking_id
    LEFT JOIN ticket.promo_redemption r ON r.booking_id = b.booking_id
    LEFT JOIN ticket.promo_code pc ON pc.promo_code_id = r.promo_code_id
    GROUP BY b.booking_id, pc.discount_pct
),
money AS (
    SELECT b.booking_id, b.total, b.status,
           (SELECT coalesce(sum(amount), 0) FROM ticket.payment p WHERE p.booking_id = b.booking_id) AS paid,
           (SELECT coalesce(sum(amount), 0) FROM ticket.refund r WHERE r.booking_id = b.booking_id) AS refunded
    FROM ticket.booking b
),
capacity AS (
    SELECT p.performance_id, count(*) AS cap,
           count(*) FILTER (WHERE ss.status = 'SOLD') AS sold
    FROM ticket.performance p JOIN ticket.seat_status ss USING (performance_id)
    GROUP BY p.performance_id
),
checks(n, check_name, ok, detail) AS (
    -- ---------------- minimum volumes ----------------
    SELECT 1, 'venues >= 6 in >= 4 cities',
           count(*) >= 6 AND count(DISTINCT city) >= 4, count(*) || ' venues, ' || count(DISTINCT city) || ' cities'
    FROM ticket.venue
    UNION ALL SELECT 2, 'halls >= 12', count(*) >= 12, count(*)::text FROM ticket.hall
    UNION ALL SELECT 3, 'seats >= 2500', count(*) >= 2500, count(*)::text FROM ticket.seat
    UNION ALL SELECT 4, 'ticket categories >= 4', count(*) >= 4, count(*)::text FROM ticket.ticket_category
    UNION ALL SELECT 5, 'organizers >= 10', count(*) >= 10, count(*)::text FROM ticket.organizer
    UNION ALL SELECT 6, 'events >= 40, all three kinds', count(*) >= 40 AND count(DISTINCT kind) = 3,
           count(*) || ' events, ' || count(DISTINCT kind) || ' kinds' FROM ticket.event
    UNION ALL SELECT 7, 'performances >= 120', count(*) >= 120, count(*)::text FROM ticket.performance
    UNION ALL SELECT 8, 'customers >= 300 in >= 8 cities', count(*) >= 300 AND count(DISTINCT city) >= 8,
           count(*) || ' customers, ' || count(DISTINCT city) || ' cities' FROM ticket.customer
    UNION ALL SELECT 9, 'staff >= 30', count(*) >= 30, count(*)::text FROM ticket.staff
    UNION ALL SELECT 10, 'bookings >= 400', count(*) >= 400, count(*)::text FROM ticket.booking
    UNION ALL SELECT 11, 'booking lines >= 1200', count(*) >= 1200, count(*)::text FROM ticket.booking_line
    UNION ALL SELECT 12, 'payments >= 350', count(*) >= 350, count(*)::text FROM ticket.payment
    UNION ALL SELECT 13, 'refunds >= 30', count(*) >= 30, count(*)::text FROM ticket.refund
    UNION ALL SELECT 14, 'promo codes >= 10', count(*) >= 10, count(*)::text FROM ticket.promo_code
    UNION ALL SELECT 15, 'redemptions >= 80', count(*) >= 80, count(*)::text FROM ticket.promo_redemption
    UNION ALL SELECT 16, 'check-ins >= 600', count(*) >= 600, count(*)::text FROM ticket.check_in
    UNION ALL SELECT 17, 'usher assignments >= 150', count(*) >= 150, count(*)::text FROM ticket.usher_assignment
    UNION ALL SELECT 18, '>= 3 performances >= 90 % sold', count(*) >= 3, count(*)::text
    FROM capacity WHERE sold >= 0.9 * cap
    -- ---------------- seat map (BR1, BR6) ----------------
    UNION ALL SELECT 20, 'seat map = every seat of the hall, per performance', count(*) = 0, count(*) || ' wrong'
    FROM (SELECT p.performance_id, s.seat_id FROM ticket.performance p
          JOIN ticket.section sc ON sc.hall_id = p.hall_id JOIN ticket.seat s ON s.section_id = sc.section_id
          EXCEPT SELECT performance_id, seat_id FROM ticket.seat_status) x
    UNION ALL SELECT 21, 'BR6 current status = latest history row', count(*) = 0, count(*) || ' wrong'
    FROM ticket.seat_status ss JOIN latest l USING (performance_id, seat_id)
    WHERE ss.status <> l.new_status
       OR ss.booking_id IS DISTINCT FROM CASE WHEN l.new_status IN ('HELD', 'SOLD') THEN l.booking_id END
    UNION ALL SELECT 22, 'BR6 history: old_status = previous new_status', count(*) = 0, count(*) || ' wrong'
    FROM hist_chain WHERE action <> 'INIT' AND old_status IS DISTINCT FROM prev_status
    UNION ALL SELECT 23, 'BR1/BR6 seats_remaining = AVAILABLE seats', count(*) = 0, count(*) || ' wrong'
    FROM ticket.performance p
    WHERE p.seats_remaining <> (SELECT count(*) FROM ticket.seat_status ss
                                WHERE ss.performance_id = p.performance_id AND ss.status = 'AVAILABLE')
    UNION ALL SELECT 24, 'seat of every line is in the hall of the booking''s performance', count(*) = 0, count(*) || ' wrong'
    FROM ticket.booking_line l JOIN ticket.booking b USING (booking_id)
    JOIN ticket.performance p USING (performance_id)
    JOIN ticket.seat s ON s.seat_id = l.seat_id JOIN ticket.section sc ON sc.section_id = s.section_id
    WHERE sc.hall_id <> p.hall_id
    -- ---------------- bookings (BR2, BR3) ----------------
    UNION ALL SELECT 30, 'BR2 confirmed within 10 minutes of the hold', count(*) = 0, count(*) || ' wrong'
    FROM ticket.booking WHERE confirmed_at > held_at + interval '10 minutes'
    UNION ALL SELECT 31, 'BR2 confirmed bookings have >= 1 line', count(*) = 0, count(*) || ' wrong'
    FROM line_sum l JOIN ticket.booking b USING (booking_id)
    WHERE b.status IN ('CONFIRMED', 'CHECKED_IN') AND l.n_lines = 0
    UNION ALL SELECT 32, 'BR2 seats of CONFIRMED/CHECKED_IN bookings are SOLD to them', count(*) = 0, count(*) || ' wrong'
    FROM ticket.booking b JOIN ticket.booking_line l USING (booking_id)
    JOIN ticket.seat_status ss ON ss.performance_id = b.performance_id AND ss.seat_id = l.seat_id
    WHERE b.status IN ('CONFIRMED', 'CHECKED_IN') AND (ss.status <> 'SOLD' OR ss.booking_id <> b.booking_id)
    UNION ALL SELECT 33, 'BR3 HELD bookings hold their seats', count(*) = 0, count(*) || ' wrong'
    FROM ticket.booking b JOIN ticket.booking_line l USING (booking_id)
    JOIN ticket.seat_status ss ON ss.performance_id = b.performance_id AND ss.seat_id = l.seat_id
    WHERE b.status = 'HELD' AND (ss.status <> 'HELD' OR ss.booking_id <> b.booking_id)
    UNION ALL SELECT 34, 'BR3 EXPIRED/CANCELLED bookings hold no seat', count(*) = 0, count(*) || ' wrong'
    FROM ticket.seat_status ss JOIN ticket.booking b USING (booking_id)
    WHERE b.status IN ('EXPIRED', 'CANCELLED')
    UNION ALL SELECT 35, 'BR3 check-ins only for CHECKED_IN bookings; each has >= 1', count(*) = 0, count(*) || ' wrong'
    FROM ticket.booking b
    WHERE (b.status = 'CHECKED_IN') <> EXISTS (SELECT 1 FROM ticket.check_in c WHERE c.booking_id = b.booking_id)
    UNION ALL SELECT 36, 'check-in within 3 h before start .. end', count(*) = 0, count(*) || ' wrong'
    FROM ticket.check_in c JOIN ticket.booking b USING (booking_id) JOIN ticket.performance p USING (performance_id)
    WHERE c.checked_in_at < p.starts_at - interval '3 hours' OR c.checked_in_at > p.ends_at
    UNION ALL SELECT 37, 'check-in by door staff of that venue', count(*) = 0, count(*) || ' wrong'
    FROM ticket.check_in c JOIN ticket.booking b USING (booking_id) JOIN ticket.performance p USING (performance_id)
    JOIN ticket.hall h ON h.hall_id = p.hall_id JOIN ticket.staff s ON s.staff_id = c.staff_id
    WHERE s.job <> 'DOOR_STAFF' OR s.venue_id <> h.venue_id
    -- ---------------- prices, promo codes, money (BR4, BR5, BR8, BR9) ----------------
    UNION ALL SELECT 40, 'BR4 line price = price list of its category (no later price change in seed)', count(*) = 0, count(*) || ' wrong'
    FROM ticket.booking_line l JOIN ticket.booking b USING (booking_id)
    JOIN ticket.seat s ON s.seat_id = l.seat_id JOIN ticket.section sc ON sc.section_id = s.section_id
    LEFT JOIN ticket.price_list pl ON pl.performance_id = b.performance_id AND pl.category_id = sc.category_id
    WHERE pl.price IS DISTINCT FROM l.unit_price
    UNION ALL SELECT 41, 'price list = every category used in the hall', count(*) = 0, count(*) || ' wrong'
    FROM ((SELECT p.performance_id, sc.category_id FROM ticket.performance p JOIN ticket.section sc USING (hall_id)
           EXCEPT SELECT performance_id, category_id FROM ticket.price_list)
          UNION ALL
          (SELECT performance_id, category_id FROM ticket.price_list
           EXCEPT SELECT p.performance_id, sc.category_id FROM ticket.performance p JOIN ticket.section sc USING (hall_id))) x
    UNION ALL SELECT 42, 'BR5 redemption inside validity period', count(*) = 0, count(*) || ' wrong'
    FROM ticket.promo_redemption r JOIN ticket.promo_code pc USING (promo_code_id)
    WHERE r.redeemed_at NOT BETWEEN pc.valid_from AND pc.valid_to
    UNION ALL SELECT 43, 'BR5 redemptions <= max_redemptions', count(*) = 0, count(*) || ' wrong'
    FROM ticket.promo_code pc
    WHERE (SELECT count(*) FROM ticket.promo_redemption r WHERE r.promo_code_id = pc.promo_code_id) > pc.max_redemptions
    UNION ALL SELECT 44, 'BR9 total = (lines - discount + 10/ticket) * 1.20', count(*) = 0, count(*) || ' wrong'
    FROM line_sum
    WHERE subtotal <> lines_total
       OR discount <> coalesce(round(lines_total * discount_pct / 100, 2), 0)
       OR service_fee <> 10.00 * n_lines
       OR vat <> round((subtotal - discount + service_fee) * 0.20, 2)
       OR total <> subtotal - discount + service_fee + vat
    UNION ALL SELECT 45, 'BR9 payments <= total', count(*) = 0, count(*) || ' wrong'
    FROM money WHERE paid > total
    UNION ALL SELECT 46, 'BR8 refunds <= payments; refunds only for CANCELLED', count(*) = 0, count(*) || ' wrong'
    FROM money WHERE refunded > paid OR (refunded > 0 AND status <> 'CANCELLED')
    UNION ALL SELECT 47, 'no payment for EXPIRED bookings', count(*) = 0, count(*) || ' wrong'
    FROM money WHERE status = 'EXPIRED' AND paid > 0
    -- ---------------- chronology ----------------
    UNION ALL SELECT 50, 'customer created before first hold', count(*) = 0, count(*) || ' wrong'
    FROM ticket.booking b JOIN ticket.customer c USING (customer_id) WHERE c.created_at > b.held_at
    UNION ALL SELECT 51, 'hold after seat map created, before performance start', count(*) = 0, count(*) || ' wrong'
    FROM ticket.booking b JOIN ticket.performance p USING (performance_id)
    WHERE b.held_at >= p.starts_at
       OR b.held_at < (SELECT min(changed_at) FROM ticket.seat_status_history h WHERE h.performance_id = p.performance_id)
    UNION ALL SELECT 52, 'cancellation before performance start', count(*) = 0, count(*) || ' wrong'
    FROM ticket.booking b JOIN ticket.performance p USING (performance_id)
    WHERE b.status = 'CANCELLED' AND b.closed_at >= p.starts_at
    UNION ALL SELECT 53, 'payment after hold; refund after cancellation', count(*) = 0, count(*) || ' wrong'
    FROM (SELECT 1 FROM ticket.payment p JOIN ticket.booking b USING (booking_id) WHERE p.paid_at < b.held_at
          UNION ALL
          SELECT 1 FROM ticket.refund r JOIN ticket.booking b USING (booking_id) WHERE r.refunded_at < b.closed_at) x
    UNION ALL SELECT 54, 'everything inside 2026', count(*) = 0, count(*) || ' wrong'
    FROM (SELECT starts_at AS t FROM ticket.performance UNION ALL SELECT held_at FROM ticket.booking
          UNION ALL SELECT paid_at FROM ticket.payment UNION ALL SELECT refunded_at FROM ticket.refund
          UNION ALL SELECT checked_in_at FROM ticket.check_in) x
    WHERE t < '2026-01-01 00:00+03' OR t >= '2027-01-01 00:00+03'
    UNION ALL SELECT 55, 'no two performances overlap in a hall (30 min changeover)', count(*) = 0, count(*) || ' wrong'
    FROM ticket.performance a JOIN ticket.performance b
      ON a.hall_id = b.hall_id AND a.performance_id < b.performance_id
     AND tstzrange(a.starts_at, a.ends_at + interval '30 minutes') && tstzrange(b.starts_at, b.ends_at + interval '30 minutes')
    -- ---------------- staff ----------------
    UNION ALL SELECT 60, 'box-office clerk sells at own venue', count(*) = 0, count(*) || ' wrong'
    FROM ticket.booking b JOIN ticket.performance p USING (performance_id) JOIN ticket.hall h ON h.hall_id = p.hall_id
    JOIN ticket.staff s ON s.staff_id = b.clerk_id
    WHERE s.job <> 'BOX_OFFICE_CLERK' OR s.venue_id <> h.venue_id
    UNION ALL SELECT 61, 'usher: job USHER, own venue, section in the performance''s hall', count(*) = 0, count(*) || ' wrong'
    FROM ticket.usher_assignment ua JOIN ticket.performance p USING (performance_id)
    JOIN ticket.hall h ON h.hall_id = p.hall_id JOIN ticket.section sc ON sc.section_id = ua.section_id
    JOIN ticket.staff s ON s.staff_id = ua.staff_id
    WHERE s.job <> 'USHER' OR s.venue_id <> h.venue_id OR sc.hall_id <> p.hall_id
    UNION ALL SELECT 62, 'every event has exactly its subtype row', count(*) = 0, count(*) || ' wrong'
    FROM ticket.event e
    WHERE (SELECT count(*) FROM ticket.concert c WHERE c.event_id = e.event_id)
        + (SELECT count(*) FROM ticket.theatre_play t WHERE t.event_id = e.event_id)
        + (SELECT count(*) FROM ticket.film_screening f WHERE f.event_id = e.event_id) <> 1
)
SELECT n, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, check_name, detail
FROM checks
ORDER BY n;
