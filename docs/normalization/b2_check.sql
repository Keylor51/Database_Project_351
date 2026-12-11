-- Part B2 — legacy_sales: 1NF fix, FD check on sample data, BCNF decomposition,
-- lossless check (EXCEPT ALL in both directions).
-- Self-contained: runs in its own schema m1_b2 and is NOT part of build.sh.
-- Run in psql:   psql -v ON_ERROR_STOP=1 -d <db> -f docs/normalization/b2_check.sql
-- Run in pgAdmin: Query Tool > Open File > F5 (runs all); then select one "-- CHECK" query and press F5 to see its result.

DROP SCHEMA IF EXISTS m1_b2 CASCADE;
CREATE SCHEMA m1_b2;
SET search_path = m1_b2;

-- 0. The legacy export exactly as the old system produced it (NOT in 1NF: "seats" is a list).
CREATE TABLE legacy_raw (
    order_no          text,
    order_date        date,
    customer_email    text,
    customer_name     text,
    customer_city     text,
    performance_code  text,
    performance_start timestamp,
    event_code        text,
    event_title       text,
    organizer_name    text,
    hall_code         text,
    venue_city        text,
    seats             text,          -- e.g. 'PAR-C12, PAR-C13, PAR-C14'
    category_code     text,
    list_price        numeric(10,2),
    paid_price        numeric(10,2)  -- price paid per seat of this line
);

INSERT INTO legacy_raw VALUES
('O-1001','2025-03-02','ayse.kaya@gmail.com','Ayşe Kaya','Istanbul','P-HAM-0314','2025-03-14 20:00','E-HAM','Hamlet','Istanbul Sahne Yapım','IST-ZORLU-1','Istanbul','PAR-C12, PAR-C13, PAR-C14','CAT1',650.00,650.00),
('O-1001','2025-03-02','ayse.kaya@gmail.com','Ayşe Kaya','Istanbul','P-HAM-0314','2025-03-14 20:00','E-HAM','Hamlet','Istanbul Sahne Yapım','IST-ZORLU-1','Istanbul','BAL-A01','CAT3',300.00,270.00),
('O-1002','2025-03-05','mert.demir@hotmail.com','Mert Demir','Ankara','P-HAM-0314','2025-03-14 20:00','E-HAM','Hamlet','Istanbul Sahne Yapım','IST-ZORLU-1','Istanbul','BOX-B02, BOX-B03','VIP',1200.00,1200.00),
-- cancelled order: the same seat of the same performance appears again in O-1004
('O-1003','2025-03-06','zeynep.aydin@gmail.com','Zeynep Aydın','Izmir','P-HAM-0315','2025-03-15 20:00','E-HAM','Hamlet','Istanbul Sahne Yapım','IST-ZORLU-1','Istanbul','PAR-C12','CAT1',650.00,650.00),
('O-1004','2025-03-08','ayse.kaya@gmail.com','Ayşe Kaya','Istanbul','P-HAM-0315','2025-03-15 20:00','E-HAM','Hamlet','Istanbul Sahne Yapım','IST-ZORLU-1','Istanbul','PAR-C12, PAR-C13','CAT1',650.00,585.00),
('O-1005','2025-04-01','can.yilmaz@yahoo.com','Can Yılmaz','Bursa','P-DUM-0412','2025-04-12 21:00','E-DUM','Duman Live','Pozitif Konser','ANK-CSO-1','Ankara','PAR-D05, PAR-D06','CAT2',450.00,450.00),
('O-1005','2025-04-01','can.yilmaz@yahoo.com','Can Yılmaz','Bursa','P-DUM-0412','2025-04-12 21:00','E-DUM','Duman Live','Pozitif Konser','ANK-CSO-1','Ankara','BOX-A01','VIP',1200.00,1200.00),
('O-1006','2025-04-03','elif.sahin@gmail.com','Elif Şahin','Antalya','P-DUM-0412','2025-04-12 21:00','E-DUM','Duman Live','Pozitif Konser','ANK-CSO-1','Ankara','BAL-F10','CAT3',300.00,300.00),
('O-1007','2025-05-20','mert.demir@hotmail.com','Mert Demir','Ankara','P-KUR-0601','2025-06-01 19:30','E-KUR','Kuru Otlar Üstüne','Bir Film Dağıtım','ESK-SINE-2','Eskişehir','PAR-A01, PAR-A02, PAR-A03, PAR-A04','CAT2',450.00,405.00);

-- 1. 1NF: one row per seat (split the repeating group).
CREATE TABLE legacy_sales AS
SELECT order_no, order_date, customer_email, customer_name, customer_city,
       performance_code, performance_start, event_code, event_title, organizer_name,
       hall_code, venue_city, trim(s) AS seat_code, category_code, list_price, paid_price
FROM legacy_raw
CROSS JOIN LATERAL unnest(string_to_array(seats, ',')) AS s;
ALTER TABLE legacy_sales ADD PRIMARY KEY (order_no, seat_code);   -- the only candidate key

-- CHECK: 1NF rows (expected 17 = 3+1+2+1+2+2+1+1+4 seats):
SELECT count(*) AS legacy_sales_rows FROM legacy_sales;

-- 2. The given FDs hold on the sample (every query must return 0 rows).
-- CHECK: FD violations (expected 0 rows each):
SELECT 'order_no' AS lhs, order_no::text FROM legacy_sales GROUP BY order_no
  HAVING count(DISTINCT (order_date, customer_email, performance_code)) > 1
UNION ALL
SELECT 'customer_email', customer_email FROM legacy_sales GROUP BY customer_email
  HAVING count(DISTINCT (customer_name, customer_city)) > 1
UNION ALL
SELECT 'performance_code', performance_code FROM legacy_sales GROUP BY performance_code
  HAVING count(DISTINCT (performance_start, event_code, hall_code)) > 1
UNION ALL
SELECT 'event_code', event_code FROM legacy_sales GROUP BY event_code
  HAVING count(DISTINCT (event_title, organizer_name)) > 1
UNION ALL
SELECT 'hall_code', hall_code FROM legacy_sales GROUP BY hall_code
  HAVING count(DISTINCT venue_city) > 1
UNION ALL
SELECT 'category_code', category_code FROM legacy_sales GROUP BY category_code
  HAVING count(DISTINCT list_price) > 1;

-- 3. Final BCNF decomposition (keys and FKs declared).
CREATE TABLE customer    (customer_email text PRIMARY KEY, customer_name text NOT NULL, customer_city text NOT NULL);
CREATE TABLE event       (event_code text PRIMARY KEY, event_title text NOT NULL, organizer_name text NOT NULL);
CREATE TABLE hall        (hall_code text PRIMARY KEY, venue_city text NOT NULL);
CREATE TABLE category    (category_code text PRIMARY KEY, list_price numeric(10,2) NOT NULL);
CREATE TABLE performance (performance_code text PRIMARY KEY, performance_start timestamp NOT NULL,
                          event_code text NOT NULL REFERENCES event, hall_code text NOT NULL REFERENCES hall);
CREATE TABLE sales_order (order_no text PRIMARY KEY, order_date date NOT NULL,
                          customer_email text NOT NULL REFERENCES customer,
                          performance_code text NOT NULL REFERENCES performance);
CREATE TABLE order_seat  (order_no text REFERENCES sales_order, seat_code text,
                          category_code text NOT NULL REFERENCES category, paid_price numeric(10,2) NOT NULL,
                          PRIMARY KEY (order_no, seat_code));

-- Each projection is loaded with SELECT DISTINCT; a duplicate key here would prove an FD wrong.
INSERT INTO customer    SELECT DISTINCT customer_email, customer_name, customer_city FROM legacy_sales;
INSERT INTO event       SELECT DISTINCT event_code, event_title, organizer_name FROM legacy_sales;
INSERT INTO hall        SELECT DISTINCT hall_code, venue_city FROM legacy_sales;
INSERT INTO category    SELECT DISTINCT category_code, list_price FROM legacy_sales;
INSERT INTO performance SELECT DISTINCT performance_code, performance_start, event_code, hall_code FROM legacy_sales;
INSERT INTO sales_order SELECT DISTINCT order_no, order_date, customer_email, performance_code FROM legacy_sales;
INSERT INTO order_seat  SELECT order_no, seat_code, category_code, paid_price FROM legacy_sales;

-- 4. Lossless check: natural join of all pieces versus the 1NF table, EXCEPT ALL both ways.
-- CHECK: Lossless check (expected 0 rows):
WITH rebuilt AS (
    SELECT o.order_no, o.order_date, c.customer_email, c.customer_name, c.customer_city,
           p.performance_code, p.performance_start, e.event_code, e.event_title, e.organizer_name,
           h.hall_code, h.venue_city, os.seat_code, os.category_code, cat.list_price, os.paid_price
    FROM sales_order o
    JOIN customer    c   USING (customer_email)
    JOIN performance p   USING (performance_code)
    JOIN event       e   ON e.event_code = p.event_code
    JOIN hall        h   ON h.hall_code  = p.hall_code
    JOIN order_seat  os  ON os.order_no  = o.order_no
    JOIN category    cat ON cat.category_code = os.category_code
), original AS (
    SELECT order_no, order_date, customer_email, customer_name, customer_city,
           performance_code, performance_start, event_code, event_title, organizer_name,
           hall_code, venue_city, seat_code, category_code, list_price, paid_price
    FROM legacy_sales
)
(SELECT 'missing after join' AS side, * FROM (SELECT * FROM original EXCEPT ALL SELECT * FROM rebuilt) a)
UNION ALL
(SELECT 'spurious after join', * FROM (SELECT * FROM rebuilt EXCEPT ALL SELECT * FROM original) b);

-- CHECK: Row counts of the decomposition:
SELECT 'customer' t, count(*) FROM customer UNION ALL SELECT 'event', count(*) FROM event
UNION ALL SELECT 'hall', count(*) FROM hall UNION ALL SELECT 'category', count(*) FROM category
UNION ALL SELECT 'performance', count(*) FROM performance UNION ALL SELECT 'sales_order', count(*) FROM sales_order
UNION ALL SELECT 'order_seat', count(*) FROM order_seat;

-- 5. Extra question: in the new schema the price depends on the performance, not on the
-- category alone. Two performances of the same event charge different CAT1 prices:
-- CHECK: Extra question: category_code -> list_price breaks with per-performance price lists (expected 1 row):
WITH price_list(performance_code, category_code, price) AS (
    VALUES ('P-HAM-0314','CAT1',650.00), ('P-HAM-0315','CAT1',720.00),   -- premiere vs. weekend
           ('P-HAM-0314','VIP',1200.00), ('P-HAM-0315','VIP',1200.00)
)
SELECT category_code, count(DISTINCT price) AS distinct_prices
FROM price_list GROUP BY category_code HAVING count(DISTINCT price) > 1;

