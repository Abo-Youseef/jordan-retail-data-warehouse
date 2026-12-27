CREATE OR REPLACE VIEW daily_sales AS
WITH sales AS (
    SELECT day,store_id,count(DISTINCT invoice_id) receipts,sum(qty) units,
           sum(qty::bigint*unit_fils) gross,sum(discount_fils) discounts,sum(amount_fils) amount
    FROM fact_sales GROUP BY day,store_id
), refunds AS (
    SELECT r.day,f.store_id,sum(r.refund_fils) refunded
    FROM fact_returns r JOIN fact_sales f USING(invoice_id,line_no)
    GROUP BY r.day,f.store_id
), events AS (SELECT day FROM sales UNION ALL SELECT day FROM refunds)
SELECT d.day,b.store_id,b.city,b.branch,coalesce(receipts,0) receipts,coalesce(units,0) units,
    round(coalesce(gross,0)/1000.0,3) gross_jod,
    round(coalesce(discounts,0)/1000.0,3) discount_jod,
    round(coalesce(refunded,0)/1000.0,3) refund_jod,
    round((coalesce(amount,0)-coalesce(refunded,0))/1000.0,3) net_jod,
    round(amount/1000.0/nullif(receipts,0),3) avg_basket_jod
FROM dim_date d CROSS JOIN dim_store b
LEFT JOIN sales USING(day,store_id) LEFT JOIN refunds USING(day,store_id)
WHERE d.day BETWEEN (SELECT min(day) FROM events) AND (SELECT max(day) FROM events);

CREATE OR REPLACE VIEW monthly_sales AS
WITH totals AS (
    SELECT month_start,city,store_id,sum(net_jod) net_jod
    FROM daily_sales JOIN dim_date USING(day) GROUP BY month_start,city,store_id
), history AS (
    SELECT *,lag(net_jod) OVER(PARTITION BY store_id ORDER BY month_start) previous_jod
    FROM totals
)
SELECT *,round((net_jod-previous_jod)*100/nullif(previous_jod,0),2) growth_pct,
       rank() OVER(PARTITION BY month_start ORDER BY net_jod DESC) branch_rank
FROM history;

CREATE OR REPLACE VIEW products AS
SELECT sku,product,category,sum(qty) units,round(sum(amount_fils)/1000.0,3) sales_jod,
       dense_rank() OVER(ORDER BY sum(qty) DESC) unit_rank
FROM fact_sales JOIN dim_product USING(sku) GROUP BY sku,product,category;

CREATE OR REPLACE VIEW customers AS
SELECT customer_id,segment,count(DISTINCT invoice_id) receipts,
       round(sum(amount_fils)/1000.0,3) sales_jod
FROM fact_sales JOIN dim_customer USING(customer_id)
WHERE customer_id<>0 GROUP BY customer_id,segment;

CREATE OR REPLACE VIEW payments AS
SELECT method,count(DISTINCT invoice_id) receipts FROM fact_sales
JOIN dim_payment_method USING(payment_id) GROUP BY method;
