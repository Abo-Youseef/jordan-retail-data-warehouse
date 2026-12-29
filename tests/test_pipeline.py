"""Integration tests create disposable schemas within the configured database."""

import os
from decimal import Decimal
from uuid import uuid4

import pandas as pd
import psycopg
import pytest

from pipeline import FIELDS, generate, init, load

SALE = [1, 1, "2026-01-01", 1, 1, 0, 2, 3, 1100, 300, 1]
REFUND = [1, 1, 1, "2026-01-03", 1, 500]


@pytest.fixture
def db():
    schema = "test_" + uuid4().hex
    with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
        conn.execute(f"CREATE SCHEMA {schema}")
        try:
            conn.execute(f"SET search_path TO {schema}")
            init(conn)
            yield conn
        finally:
            conn.execute(f"DROP SCHEMA {schema} CASCADE")


@pytest.fixture
def send(db, tmp_path):
    def submit(*rows, kind="sales"):
        path = tmp_path / "sample.csv"
        pd.DataFrame(rows, columns=FIELDS[kind]).to_csv(path, index=False)
        return load(db, kind, path)

    return submit


def test_replay_and_invoice_grain(db, send):
    rows = [SALE, SALE, [1, 2, *SALE[2:]]]
    assert send(*rows) == (3, 2, 0, 1, 0)
    assert send(*rows) == (3, 0, 0, 3, 0)
    assert db.execute(
        "SELECT receipts,units,avg_basket_jod FROM daily_sales WHERE store_id=1"
    ).fetchone() == (1, 6, 6)


def test_revision_and_late_delivery(db, send):
    send(SALE)
    assert send([*SALE[:7], 4, 1100, 300, 2])[2] == 1
    assert send(SALE)[3] == 1
    assert db.execute("SELECT amount_fils FROM fact_sales").fetchone() == (4100,)


def test_conflict_rolls_back_and_logs(db, send):
    send(SALE)
    with pytest.raises(psycopg.errors.RaiseException):
        send([2, *SALE[1:]], [*SALE[:7], 4, *SALE[8:]])
    assert db.execute("SELECT count(*) FROM fact_sales").fetchone() == (1,)
    assert db.execute("SELECT status FROM etl_run ORDER BY run_id DESC").fetchone() == (
        "failed",
    )


def test_invalid_values(db, send):
    rows = []
    for col, value in [
        (7, "bad"),
        (7, 0),
        (2, "2026-02-30"),
        (9, 3301),
        (3, 99),
        (4, 99),
        (8, -1),
    ]:
        row = SALE.copy()
        row[col] = value
        rows.append(row)
    assert send(*rows, SALE) == (8, 1, 0, 0, 7)
    assert db.execute("SELECT count(*) FROM rejects").fetchone() == (7,)


def test_partial_refunds_no_fanout(db, send):
    send(SALE)
    rows = [REFUND, [2, *REFUND[1:]]]
    assert send(*rows, kind="returns")[1] == 2
    assert send(*rows, kind="returns")[3] == 2
    assert db.execute(
        "SELECT net_jod FROM daily_sales WHERE store_id=1 ORDER BY day"
    ).fetchall() == [(3,), (0,), (-1,)]
    assert send([3, *REFUND[1:4], 2, 100], kind="returns")[-1] == 1
    assert send([4, *REFUND[1:4], 1, 2100], kind="returns")[-1] == 1


def test_missing_sale_replay(send):
    assert send(REFUND, kind="returns")[-1] == 1
    send(SALE)
    assert send(REFUND, kind="returns")[1] == 1


def test_update_below_refunded_amount(db, send):
    send(SALE)
    send(REFUND, kind="returns")
    with pytest.raises(psycopg.errors.RaiseException):
        send([*SALE[:7], 1, 100, 0, 2])
    assert db.execute("SELECT amount_fils FROM fact_sales").fetchone() == (3000,)


def test_header_mismatch(db, send):
    with pytest.raises(psycopg.errors.RaiseException):
        send(SALE, [1, 2, SALE[2], 2, *SALE[4:]])
    assert db.execute("SELECT count(*) FROM fact_sales").fetchone() == (0,)


def test_bad_layout(db, tmp_path):
    path = tmp_path / "bad.csv"
    path.write_text("wrong,fields\n1,2\n")
    with pytest.raises(ValueError):
        load(db, "sales", path)


def test_full_reconciliation(db, tmp_path):
    generate(tmp_path)
    assert load(db, "sales", tmp_path / "base.csv") == (80002, 80000, 0, 1, 1)
    assert load(db, "sales", tmp_path / "delta.csv") == (20100, 20000, 100, 0, 0)
    assert load(db, "returns", tmp_path / "refunds.csv") == (500, 500, 0, 0, 0)
    assert db.execute(
        "SELECT count(*),sum(receipts),sum(net_jod) FROM daily_sales"
    ).fetchone() == (360, 50000, Decimal("852291.700"))
    assert db.execute(
        "SELECT count(*),sum(amount_fils) FROM fact_sales"
    ).fetchone() == (100000, 852541700)
