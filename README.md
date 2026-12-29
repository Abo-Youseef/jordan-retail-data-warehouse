# Jordan Retail Data Warehouse

**[Open the project and setup instructions](https://github.com/zoulqqq/jordan-retail-data-warehouse/tree/jordan-retail-data-warehouse)** · [Data model](https://github.com/zoulqqq/jordan-retail-data-warehouse/blob/jordan-retail-data-warehouse/docs/design.md) · [Monthly sales report](https://github.com/zoulqqq/jordan-retail-data-warehouse/blob/jordan-retail-data-warehouse/examples/monthly_sales.csv)

How do corrected receipts and partial refunds affect a store’s sales reports? This project uses 50,000 synthetic receipts from stores in Amman, Zarqa, Irbid and Aqaba to explore that question.

The incremental ETL pipeline uses Python, pandas and PostgreSQL 16. The monthly report compares net sales in JOD, month-over-month growth and branch rankings.

## Run locally

The code and Docker Compose setup are on the `jordan-retail-data-warehouse` branch.

```bash
git clone --branch jordan-retail-data-warehouse --single-branch https://github.com/zoulqqq/jordan-retail-data-warehouse.git
cd jordan-retail-data-warehouse
```

Follow the [project README](https://github.com/zoulqqq/jordan-retail-data-warehouse/blob/jordan-retail-data-warehouse/README.md) for setup and execution.
