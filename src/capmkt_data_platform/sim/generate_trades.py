from __future__ import annotations

import random
from datetime import date, timedelta
from decimal import Decimal

import psycopg


def generate_sim_trades(
    conn: psycopg.Connection,
    *,
    batch_id: str,
    trade_date: date | None = None,
    trades_per_day: int = 50,
    break_rate: float = 0.02,
    seed: int = 42,
) -> dict[str, int]:
    """Generate synthetic equity trades in raw.sim_trades with ~2% deliberate breaks.

    If `trade_date` is provided, only that date is simulated and replaced for `batch_id`.
    Otherwise, every loaded trading day in `core.fct_daily_prices` is simulated.
    """
    rng = random.Random(
        seed if trade_date is None else f"{seed}-{trade_date.isoformat()}"
    )
    accounts = ["ACCT-EQ-001", "ACCT-EQ-002", "ACCT-INST-01", "ACCT-PROP-09"]

    with conn.cursor() as cur:
        if trade_date is not None:
            cur.execute(
                "DELETE FROM raw.sim_trades WHERE generated_batch = %s AND trade_date = %s;",
                (batch_id, trade_date),
            )
            cur.execute(
                """
                SELECT trade_date, isin, low_price, high_price, close_price
                FROM core.fct_daily_prices
                WHERE series = 'EQ'
                  AND isin IS NOT NULL
                  AND low_price > 0
                  AND trade_date = %s
                ORDER BY symbol;
                """,
                (trade_date,),
            )
        else:
            cur.execute(
                "DELETE FROM raw.sim_trades WHERE generated_batch = %s;", (batch_id,)
            )
            cur.execute(
                """
                SELECT trade_date, isin, low_price, high_price, close_price
                FROM core.fct_daily_prices
                WHERE series = 'EQ' AND isin IS NOT NULL AND low_price > 0
                ORDER BY trade_date, symbol;
                """
            )
        market_rows = cur.fetchall()

        cur.execute(
            "SELECT cal_date FROM ref.trading_calendar WHERE is_trading_day = false LIMIT 20;"
        )
        holidays = [r[0] for r in cur.fetchall()]

    if not market_rows:
        return {"inserted": 0, "injected_breaks": 0}

    by_date: dict[date, list[tuple]] = {}
    for row in market_rows:
        by_date.setdefault(row[0], []).append(row)

    to_insert: list[tuple] = []
    injected_breaks = 0

    for t_date, rows in sorted(by_date.items()):
        sample = rng.sample(rows, min(trades_per_day, len(rows)))
        for _, isin, low_p, high_p, _close_p in sample:
            acct = rng.choice(accounts)
            side = rng.choice(["B", "S"])
            qty = rng.randint(10, 500) * 10
            price = round(Decimal(str(rng.uniform(float(low_p), float(high_p)))), 4)
            trade_dt = t_date

            if rng.random() < break_rate:
                injected_breaks += 1
                break_kind = rng.choice(
                    ["UNKNOWN_ISIN", "INVALID_QTY", "OUTSIDE_RANGE", "NON_TRADING_DAY"]
                )
                if break_kind == "UNKNOWN_ISIN":
                    isin = "INE999Z99999"
                elif break_kind == "INVALID_QTY":
                    qty = 0
                elif break_kind == "OUTSIDE_RANGE":
                    price = round(high_p * Decimal("1.15"), 4)
                elif break_kind == "NON_TRADING_DAY" and holidays:
                    trade_dt = rng.choice(holidays)
                else:
                    trade_dt = t_date + timedelta(days=(5 - t_date.weekday()) % 7 or 7)

            to_insert.append((batch_id, trade_dt, acct, isin, side, qty, price))

    with conn.cursor() as cur:
        cur.executemany(
            """
            INSERT INTO raw.sim_trades
                (generated_batch, trade_date, account_id, isin, side, quantity, price)
            VALUES (%s, %s, %s, %s, %s, %s, %s);
            """,
            to_insert,
        )
    conn.commit()
    return {"inserted": len(to_insert), "injected_breaks": injected_breaks}
