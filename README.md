# Jordan Retail Data Warehouse

[Omar Alzoul](https://github.com/zoulqqq) · Python · pandas · PostgreSQL 16 · Docker Compose

This warehouse tracks 50,000 synthetic receipts from four stores in Amman, Zarqa, Irbid and Aqaba. It answers two questions that affect daily sales reports. What happens when a store resends a corrected receipt? How do partial refunds affect sales on the day the customer returns an item?

[Data model and operations](docs/design.md) · [Monthly report](examples/monthly_sales.csv) · [Product ranking](examples/products.csv)

## Q1 2026 results

| Q1 measure | Verified result |
|---|---:|
| Distinct receipts | 50,000 |
| Sales lines | 100,000 |
| Units sold before returns | 301,002 |
| Gross sales | 855,865.700 JOD |
| Line discounts | 3,324.000 JOD |
| Refunds | 250.000 JOD |
| **Net sales** | **852,291.700 JOD** |

Amman moved from fourth place in January to first in March. Its March net sales were 75,728.850 JOD, up 13.08% from February. These are monthly totals over different numbers of days. Yogurt led by units and olive oil led by value after discounts, before returns. The CSV reports above show the branch and product rankings.

## How corrections and refunds work

- **Corrections.** The invoice ID and line number identify a sale. A higher revision updates that line. Replaying the original file leaves the correction in place.
- **Refunds.** Each refund references the original line and carries its own date. The daily report sums sales and refunds separately before joining by store and day. This keeps two partial refunds from counting the same sale twice.
- **Verification.** [GitHub Actions](https://github.com/zoulqqq/jordan-retail-data-warehouse/actions/runs/52178121965) ran the integration tests, loaded the sample data twice and compared the daily reports.

## Run with Docker Compose

Install Docker with the Compose v2 plugin. From a terminal, clone the project branch and run the demo. If you downloaded the ZIP, start in its extracted folder and skip the first two commands.

```sh
git clone --single-branch --branch jordan-retail-data-warehouse https://github.com/zoulqqq/jordan-retail-data-warehouse.git jordan-retail
cd jordan-retail
docker compose run --build --rm etl
docker compose run --rm etl python -m pytest -q
```

Open **reports/monthly_sales.csv**. Run the demo again to verify that the warehouse is unchanged. Every attempt creates fresh audit rows. Stop the database with `docker compose down`. Its named volume persists. Use a separate Compose project or fresh database for experiments to keep the reference totals reproducible.

### Query the warehouse

```sh
docker compose exec db psql -U retail -d retail
```

```sql
SELECT month_start, city, net_jod, growth_pct
FROM monthly_sales WHERE branch_rank = 1 ORDER BY month_start;

SELECT run_id, batch, status, received, inserted, updated, unchanged, rejected
FROM etl_run ORDER BY run_id;

SELECT reason, count(*) FROM rejects GROUP BY reason;
```

## Architecture

```mermaid
flowchart TD
    A["POS delta files"] --> B["Python and pandas · format checks"]
    B --> C["PostgreSQL COPY · temporary staging"]
    C --> D["Stored procedures · validate and merge"]
    B --> E["Rejected rows"]
    D --> E
    D --> F["Sales and return facts"]
    G["Five dimensions"] --> F
    F --> H["SQL views · CTEs and windows"]
    H --> I["CSV reports"]
    D --> J["Load audit and rollback logs"]
```

Each file commits independently. A PostgreSQL transaction lock serializes writers. If a file fails, its transaction rolls back and the audit log records the error.

## Expected first load

| File | Received | Inserted | Updated | Unchanged | Rejected |
|---|---:|---:|---:|---:|---:|
| base.csv | 80,002 | 80,000 | 0 | 1 | 1 |
| delta.csv | 20,100 | 20,000 | 100 | 0 | 0 |
| refunds.csv | 500 | 500 | 0 | 0 | 0 |

A replay inserts and updates zero rows. The intentionally invalid row is quarantined again. The 100 revisions explain why source rows exceed final sales lines.

## Code map

| File | Responsibility |
|---|---|
| [pipeline.py](pipeline.py) | Generate fixtures, validate CSV fields, stream rows with COPY, track each file and export reports |
| [schema.sql](sql/schema.sql) | Dimensions, fact tables, constraints and indexes |
| [load.sql](sql/load.sql) | Revision handling, deduplication, receipt rules and cumulative refund limits |
| [reports.sql](sql/reports.sql) | Daily and monthly KPIs, customers, payments and product ranks |
| [Integration tests](tests/test_pipeline.py) | Ten scenarios on PostgreSQL, including a complete reconciliation |
| [GitHub Actions](.github/workflows/test.yml) | Build containers, test, replay and compare outputs |

### Native alternative

Use Python 3.12 and a dedicated PostgreSQL 16 database. Set DATABASE_URL in your shell to its PostgreSQL connection URI. The role needs permission to create schemas for the tests.

```sh
python -m pip install -r requirements.txt
python pipeline.py demo
python -m pytest -q
```

The demo uses a local database password with no published database port. Change RETAIL_PASSWORD before the first Compose startup if needed. Keep credentials, input data and generated reports out of Git.
