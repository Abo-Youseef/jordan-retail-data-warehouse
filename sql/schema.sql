-- Source IDs are stable across the simulated chain.
CREATE TABLE IF NOT EXISTS dim_store (
    store_id int PRIMARY KEY, branch text NOT NULL, city text NOT NULL
);
INSERT INTO dim_store VALUES (1,'Abdali','Amman'),(2,'Central','Zarqa'),
    (3,'University','Irbid'),(4,'Marina','Aqaba') ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS dim_product (
    sku int PRIMARY KEY, product text NOT NULL, category text NOT NULL
);
INSERT INTO dim_product VALUES (1,'Milk','Dairy'),(2,'Rice','Pantry'),
    (3,'Coffee','Drinks'),(4,'Tea','Drinks'),(5,'Olive oil','Pantry'),
    (6,'Yogurt','Dairy') ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS dim_customer (
    customer_id int PRIMARY KEY, segment text NOT NULL
);
INSERT INTO dim_customer SELECT n, CASE WHEN n=0 THEN 'Guest'
    WHEN n%5=0 THEN 'Gold' ELSE 'Member' END
FROM generate_series(0,1000) n ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS dim_payment_method (
    payment_id int PRIMARY KEY, method text NOT NULL
);
INSERT INTO dim_payment_method VALUES (1,'Cash'),(2,'Card'),(3,'Wallet')
ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS dim_date (
    day date PRIMARY KEY, month_start date NOT NULL, weekday int NOT NULL
);
INSERT INTO dim_date SELECT d::date, date_trunc('month',d)::date, extract(isodow FROM d)
FROM generate_series(timestamp '2026-01-01',timestamp '2026-12-31',interval '1 day') d
ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS etl_run (
    run_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch text NOT NULL, started_at timestamptz DEFAULT clock_timestamp(),
    finished_at timestamptz, status text NOT NULL, error text,
    received int DEFAULT 0, inserted int DEFAULT 0, updated int DEFAULT 0,
    unchanged int DEFAULT 0, rejected int DEFAULT 0,
    CHECK (status <> 'success' OR received=inserted+updated+unchanged+rejected)
);
CREATE TABLE IF NOT EXISTS rejects (
    run_id bigint REFERENCES etl_run, row_no int, reason text NOT NULL,
    payload jsonb NOT NULL, PRIMARY KEY(run_id,row_no)
);
CREATE TABLE IF NOT EXISTS fact_sales (
    invoice_id bigint, line_no int, day date NOT NULL REFERENCES dim_date,
    store_id int NOT NULL REFERENCES dim_store, sku int NOT NULL REFERENCES dim_product,
    customer_id int NOT NULL REFERENCES dim_customer,
    payment_id int NOT NULL REFERENCES dim_payment_method,
    qty int NOT NULL CHECK (qty>0), unit_fils int NOT NULL CHECK(unit_fils>=0),
    discount_fils bigint NOT NULL CHECK (discount_fils BETWEEN 0 AND qty::bigint*unit_fils),
    amount_fils bigint GENERATED ALWAYS AS (qty::bigint*unit_fils-discount_fils) STORED,
    revision int NOT NULL CHECK(revision>0), run_id bigint REFERENCES etl_run,
    PRIMARY KEY(invoice_id,line_no)
);
CREATE INDEX IF NOT EXISTS sales_day_store ON fact_sales(day,store_id);

CREATE TABLE IF NOT EXISTS fact_returns (
    refund_id bigint PRIMARY KEY, invoice_id bigint NOT NULL, line_no int NOT NULL,
    day date NOT NULL REFERENCES dim_date, qty int NOT NULL CHECK(qty>0),
    refund_fils bigint NOT NULL CHECK(refund_fils>0), run_id bigint REFERENCES etl_run,
    FOREIGN KEY(invoice_id,line_no) REFERENCES fact_sales(invoice_id,line_no)
);
CREATE INDEX IF NOT EXISTS refunds_source ON fact_returns(invoice_id,line_no);
