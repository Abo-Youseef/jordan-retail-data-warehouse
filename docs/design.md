# Warehouse design and operating guide

## From business questions to tables

Branch managers need daily net sales and average receipts. Buyers need product rankings by units. Finance needs a traceable link between partial refunds and the original receipt. The original SQLite schema stored sale ID, store, day, quantity and price. Without separate receipt and line identifiers, it could not reliably group items into baskets. A seeded POS simulator now emits complete receipts, with two numbered lines per demo receipt. The loader also accepts other line counts.

## Model

```mermaid
erDiagram
    dim_date ||--o{ fact_sales : sold
    dim_store ||--o{ fact_sales : at
    dim_customer ||--o{ fact_sales : purchased
    dim_product ||--o{ fact_sales : item
    dim_payment_method ||--o{ fact_sales : paid
    fact_sales ||--o{ fact_returns : refunded
    dim_date ||--o{ fact_returns : returned
```

The sales star uses five dimensions. The return fact references the original line to inherit its product and selling branch. A refund is recognized on the refund day. Sales and refunds share the date dimension.

| Object | Grain and rules |
|---|---|
| fact_sales | One numbered receipt line. Composite primary key (invoice_id, line_no). Invoice IDs are unique across stores. One store, day, customer and payment method per receipt. |
| fact_returns | One immutable refund line per refund_id. Must match an existing sale. Cumulative quantity and money cannot exceed the sale. |
| dim_date | One Jordan business date in 2026, month start and ISO weekday. |
| dim_store | One branch per store_id, with city and branch name. All four assumed open during the demo. |
| dim_product | One SKU per product. Historical price belongs to the sale. |
| dim_customer | Customer IDs 1–1000 plus 0 for guest purchases. Guest sales count in totals and are excluded from individual customer ranks. |
| dim_payment_method | One ID for each of cash, card and wallet. |
| etl_run / rejects | One audit per attempt and one rejection per invalid input record per attempt. Row numbers include the header. |

## Input contracts

Use UTF-8 CSV with these exact ordered headers. IDs, quantities, revisions and money are whole numbers. Use YYYY-MM-DD for day, already in Jordan local time. Unit prices are in fils. A discount applies to the entire line. Example sale and subsequent refund:

```csv
invoice_id,line_no,day,store_id,sku,customer_id,payment_id,qty,unit_fils,discount_fils,revision
90001,1,2026-01-01,1,1,0,2,3,1100,300,1
```

```csv
refund_id,invoice_id,line_no,day,qty,refund_fils
90001,90001,1,2026-01-03,1,500
```

Save files under data/inbox on the host. Run these commands after building the image. Use a separate database for custom data.

```sh
docker compose run --rm etl python pipeline.py init
docker compose run --rm etl python pipeline.py sales data/inbox/sales.csv
docker compose run --rm etl python pipeline.py returns data/inbox/returns.csv
docker compose run --rm etl python pipeline.py export
```

## Load rules and recovery

1. The producer sends changed lines in a delta file, with a monotonically increasing revision per line. The consumer reads the entire supplied file. There is no timestamp watermark. Send at most one distinct version of each line per file.
2. Invalid values, unknown dimensions and unmatched returns enter rejects. Inspect the reason and payload, fix the source and replay. Incomplete receipts can result from row-level quarantine. Review rejects before publishing financial totals.
3. Exact repeats and stale revisions are unchanged. Conflicting versions, changed identifying attributes or an inconsistent invoice header fail the file. A revision cannot reduce a sale below previously refunded totals.
4. A failed transaction rolls back the file. Earlier committed files remain. Read etl_run.error and replay the corrected file. A hard crash may leave a running audit entry. Check the database before retrying.
5. Check received = inserted + updated + unchanged + rejected on every success. Compare sales totals to source controls. Tests use disposable schemas and check reference amounts for the complete fixture.

## Measures

- Gross = sum of quantity times unit price. Net = gross less line discounts and refunds. Divide integer fils by 1,000 for JOD.
- Average basket = sales after discounts before refunds divided by distinct receipts. It is null on days without sales. Recalculate it at the required grain instead of averaging branch averages.
- Daily results span the first to last event with zeros for inactive days. Monthly growth uses LAG by branch and returns null for missing or zero prior totals.
- Products and customers show sales after discounts before refunds. Payments count receipts. The demo compares four branches, so branch and city rankings coincide here.

## Boundaries

This is a local batch project. The dimensions use stable source keys and current attributes. There is no change history for dimension labels, deletion feed, split tender, tax calculation, automatic schedule or production monitoring. Source files must fit in memory. Refund validation runs sequentially for a small refund stream. The demo regenerates its own data/demo directory. Keep custom files in data/inbox.
