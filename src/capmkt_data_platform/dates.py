"""Date helpers shared by the CLI.

`--date today` must mean the *India* date, because NSE publishes in IST and the
Kubernetes CronJob and Airflow schedules run on IST. Containers run in UTC, so
never rely on the container's local date.
"""

from __future__ import annotations

from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

IST = ZoneInfo("Asia/Kolkata")
DATE_FORMAT = "%Y-%m-%d"


def today_ist() -> date:
    return datetime.now(IST).date()


def parse_trade_date(value: str, *, today: date | None = None) -> date:
    """Accept YYYY-MM-DD, 'today' or 'yesterday' (relative to the India date)."""
    base = today or today_ist()
    text = value.strip().lower()
    if text == "today":
        return base
    if text == "yesterday":
        return base - timedelta(days=1)
    try:
        return datetime.strptime(text, DATE_FORMAT).date()
    except ValueError as exc:
        raise ValueError(
            f"invalid date {value!r}: use YYYY-MM-DD, 'today' or 'yesterday'"
        ) from exc
