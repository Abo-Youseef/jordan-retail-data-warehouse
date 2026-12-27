"""Load independent POS delta files into PostgreSQL and export analytical views."""

import argparse
import logging
import os
import random
from datetime import date, timedelta
from pathlib import Path

import pandas as pd
import psycopg
from psycopg.types.json import Jsonb

logger = logging.getLogger(__name__)
SQL = Path(__file__).parent / "sql"
FIELDS = {
    "sales": [
        "invoice_id",
        "line_no",
        "day",
        "store_id",
        "sku",
        "customer_id",
        "payment_id",
        "qty",
        "unit_fils",
        "discount_fils",
        "revision",
    ],
    "returns": ["refund_id", "invoice_id", "line_no", "day", "qty", "refund_fils"],
}
REPORTS = {
    "daily_sales": "day,store_id",
    "monthly_sales": "month_start,branch_rank,store_id",
    "products": "unit_rank,sku",
    "customers": "sales_jod desc,customer_id",
    "payments": "receipts desc,method",
    "etl_run": "run_id",
}


def init(db):
    with db.transaction():
        for name in ("schema", "load", "reports"):
            db.execute((SQL / f"{name}.sql").read_text(encoding="utf-8"))


def stage(db, kind, path, run):
    cols = FIELDS[kind]
    frame = pd.read_csv(path, dtype=str, keep_default_na=False, encoding="utf-8-sig")
    if list(frame) != cols or not isinstance(frame.index, pd.RangeIndex):
        raise ValueError("Unexpected CSV layout")
    ok = pd.Series(True, index=frame.index, dtype=bool)
    for col in cols:
        values = frame[col].str.strip()
        frame[col] = values
        if col == "day":
            ok &= (
                values.str.fullmatch(r"\d{4}-\d{2}-\d{2}")
                & pd.to_datetime(values, format="%Y-%m-%d", errors="coerce").notna()
            )
        else:
            digits = (
                18
                if col in ("invoice_id", "refund_id", "discount_fils", "refund_fils")
                else 9
            )
            ok &= values.str.fullmatch(rf"-?[0-9]{{1,{digits}}}")
    for i, row in frame[~ok].iterrows():
        db.execute(
            "INSERT INTO rejects VALUES (%s,%s,'invalid format',%s)",
            (run, i + 2, Jsonb(row.to_dict())),
        )
    types = [
        f"{c} {'date' if c == 'day' else 'bigint' if c in ('invoice_id', 'refund_id', 'discount_fils', 'refund_fils') else 'int'}"
        for c in cols
    ]
    db.execute(
        "CREATE TEMP TABLE stage(row_no int," + ",".join(types) + ") ON COMMIT DROP"
    )
    with db.cursor().copy("COPY stage FROM STDIN") as copy:
        for i, *row in frame[ok].itertuples(name=None):
            copy.write_row((i + 2, *row))
    return len(frame)


def load(db, kind, path):
    """Use an autocommit connection so the failure audit survives rollback."""
    if not db.autocommit or kind not in FIELDS:
        raise ValueError("Expected autocommit and a known file type")
    run = db.execute(
        "INSERT INTO etl_run(batch,status) VALUES (%s,'running') RETURNING run_id",
        (kind + ":" + path.name,),
    ).fetchone()[0]
    try:
        with db.transaction():
            db.execute("SELECT pg_advisory_xact_lock(287061)")
            total = stage(db, kind, path, run)
            db.execute(f"CALL load_{kind}(%s)", (run,))
            result = db.execute(
                """UPDATE etl_run SET received=%s, status='success',finished_at=clock_timestamp(),
                rejected=r.n, unchanged=%s-inserted-updated-r.n
                FROM (SELECT count(*) n FROM rejects WHERE run_id=%s) r
                WHERE run_id=%s RETURNING received,inserted,updated,unchanged,rejected""",
                (total, total, run, run),
            ).fetchone()
            if min(result) < 0:
                raise ValueError("Invalid audit counts")
    except Exception as error:
        db.execute(
            "UPDATE etl_run SET status='failed',error=%s,finished_at=clock_timestamp() WHERE run_id=%s",
            (str(error)[:500], run),
        )
        logger.exception("Batch %s rolled back", run)
        raise
    logger.info("%s received/inserted/updated/unchanged/rejected %s", path.name, result)
    return result


def generate(folder):
    folder.mkdir(exist_ok=True, parents=True)
    rng = random.Random(42)
    rows = []
    for invoice in range(1, 50001):
        day = date(2026, 1, 1) + timedelta(days=(invoice - 1) * 90 // 50000)
        store = rng.randint(1, 4)
        customer = rng.randint(0, 1000) if invoice % 5 else 0
        payment = rng.randint(1, 3)
        for line in (1, 2):
            sku = rng.randint(1, 6)
            price = [1250, 5000, 2000, 1500, 6500, 800][sku - 1]
            rows.append(
                [
                    invoice,
                    line,
                    day,
                    store,
                    sku,
                    customer,
                    payment,
                    rng.randint(1, 5),
                    price,
                    rng.choice([0, 0, 100]),
                    1,
                ]
            )

    def write(name, data, kind="sales"):
        pd.DataFrame(data, columns=FIELDS[kind]).to_csv(folder / name, index=False)

    write("base.csv", rows[:80000] + [rows[0], rows[1][:7] + [0, *rows[1][8:]]])
    write(
        "delta.csv",
        rows[80000:] + [r[:7] + [r[7] + 1, *r[8:10], 2] for r in rows[:100]],
    )
    write(
        "refunds.csv",
        [[n, n, 1, "2026-03-31", 1, 500] for n in range(1, 501)],
        "returns",
    )


def export(db, folder):
    folder.mkdir(exist_ok=True, parents=True)
    with db.transaction():
        db.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
        for view, order in REPORTS.items():
            with (
                db.cursor().copy(
                    f"COPY (SELECT * FROM {view} ORDER BY {order}) TO STDOUT CSV HEADER"
                ) as stream,
                (folder / f"{view}.csv").open("wb") as out,
            ):
                for block in stream:
                    out.write(block)


if __name__ == "__main__":
    logging.basicConfig(
        level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s"
    )
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "action", choices=["demo", "init", "export", *FIELDS], nargs="?", default="demo"
    )
    parser.add_argument("file", type=Path, nargs="?")
    args = parser.parse_args()
    if args.action in FIELDS and not args.file:
        parser.error("Supply a CSV path")
    with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
        if args.action in ("demo", "init"):
            init(conn)
        if args.action == "demo":
            folder = Path("data/demo")
            generate(folder)
            for kind, name in [
                ("sales", "base.csv"),
                ("sales", "delta.csv"),
                ("returns", "refunds.csv"),
            ]:
                load(conn, kind, folder / name)
        elif args.action in FIELDS:
            load(conn, args.action, args.file)
        if args.action in ("demo", "export"):
            export(conn, Path("reports"))
