"""CLI commands for the trading calendar. Register them on the main app with two lines in cli.py:

from capmkt_data_platform.calendar_cli import register
register(app)            # put this before `if __name__ == "__main__": app()`

load-calendar     build and store ref.trading_calendar (idempotent; safe to run daily)
is-trading-day    exit 0 = trading day or unknown (proceed), exit 99 = known closed day (skip), exit 1 = error
row 100 and 157 # noqa: BLE001 - report any database problem as a failed run
"""

from __future__ import annotations

import json
import logging
from datetime import date
from pathlib import Path
from typing import Annotated

import typer

from capmkt_data_platform.dates import parse_trade_date, today_ist
from capmkt_data_platform.trading_calendar import (
    build_rows,
    fetch_observed,
    lookup,
    read_holidays,
    upsert_rows,
)

log = logging.getLogger(__name__)

EXIT_OK = 0
EXIT_FAILED = 1
EXIT_CLOSED = 99


def _day(value: str) -> date:
    try:
        return parse_trade_date(value)
    except ValueError as exc:
        raise typer.BadParameter(str(exc)) from exc


def load_calendar(
    start: Annotated[
        str | None,
        typer.Option(
            "--from",
            help="First date (default: 1 January of the first year in the holiday file)",
        ),
    ] = None,
    end: Annotated[
        str | None,
        typer.Option("--to", help="Last date (default: 31 December of NEXT year)"),
    ] = None,
    holidays: Annotated[
        Path | None,
        typer.Option(
            "--holidays",
            help="Holiday file (default: nse_holidays.csv next to datasets.yml)",
        ),
    ] = None,
    dataset: Annotated[str, typer.Option("--dataset")] = "bhavcopy_cm",
    observe_after_days: Annotated[
        int,
        typer.Option(
            help="A NO_FILE result counts as a closed day only after this many days (late files)"
        ),
    ] = 2,
    dry_run: Annotated[
        bool, typer.Option("--dry-run", help="Print the summary, write nothing")
    ] = False,
) -> None:
    """Build ref.trading_calendar from the official holiday list and the loads actually observed."""
    from capmkt_data_platform.db import connect
    from capmkt_data_platform.settings import get_settings

    settings = get_settings()
    path = holidays or Path(settings.datasets_file).parent / "nse_holidays.csv"
    try:
        listed = read_holidays(path)
    except (OSError, ValueError) as exc:
        log.error("%s", exc)
        raise typer.Exit(EXIT_FAILED) from exc
    if not listed:
        log.error("%s has no rows", path)
        raise typer.Exit(EXIT_FAILED)

    today = today_ist()
    first = _day(start) if start else date(min(item.day for item in listed).year, 1, 1)
    last = _day(end) if end else date(today.year + 1, 12, 31)

    conn = None
    try:
        conn = connect(settings, autocommit=False)
        observed = fetch_observed(conn, dataset, first, last)
        report = build_rows(first, last, listed, observed, today, observe_after_days)
        if not dry_run:
            upsert_rows(conn, report.rows)
            conn.commit()
    except Exception as exc:
        log.error("could not build the calendar: %s", exc)
        raise typer.Exit(EXIT_FAILED) from exc
    finally:
        if conn is not None:
            conn.close()

    trading = sum(1 for r in report.rows if r.is_trading_day)
    if report.years_without_official_list:
        log.warning(
            "no official holiday list for %s: those weekdays are assumed to be trading days (source weekday_rule_unverified)",
            report.years_without_official_list,
        )
    for day in report.unlisted_closures:
        log.warning(
            "%s: no file was published, but the official list does not mention it. Check the exchange's circulars.",
            day,
        )
    for day in report.conflicts:
        log.warning(
            "%s: the official list says closed, but data was loaded for it. The observed data wins.",
            day,
        )
    typer.echo(
        json.dumps(
            {
                "from": first.isoformat(),
                "to": last.isoformat(),
                "rows": len(report.rows),
                "trading_days": trading,
                "closed_days": len(report.rows) - trading,
                "unlisted_closures": [d.isoformat() for d in report.unlisted_closures],
                "conflicts": [d.isoformat() for d in report.conflicts],
                "years_without_official_list": report.years_without_official_list,
                "written": not dry_run,
            }
        )
    )
    raise typer.Exit(EXIT_OK)


def is_trading_day(
    trade_date: Annotated[
        str,
        typer.Option("--date", help="YYYY-MM-DD, 'today' or 'yesterday' (India date)"),
    ],
) -> None:
    """Exit 99 if the calendar says the exchange is closed, otherwise 0. A date the calendar does not know is
    treated as a trading day, so a missing or stale calendar never stops the pipeline."""
    from capmkt_data_platform.db import connect
    from capmkt_data_platform.settings import get_settings

    day = _day(trade_date)
    conn = None
    try:
        conn = connect(get_settings(), autocommit=True)
        found = lookup(conn, day)
    except Exception as exc:
        log.error("could not read the calendar: %s", exc)
        raise typer.Exit(EXIT_FAILED) from exc
    finally:
        if conn is not None:
            conn.close()

    if found is None:
        typer.echo(
            json.dumps(
                {
                    "date": day.isoformat(),
                    "is_trading_day": None,
                    "note": "not in calendar, proceeding",
                }
            )
        )
        raise typer.Exit(EXIT_OK)
    is_open, description, source = found
    typer.echo(
        json.dumps(
            {
                "date": day.isoformat(),
                "is_trading_day": is_open,
                "holiday_desc": description,
                "source": source,
            }
        )
    )
    raise typer.Exit(EXIT_OK if is_open else EXIT_CLOSED)


def register(app: typer.Typer) -> None:
    app.command("load-calendar")(load_calendar)
    app.command("is-trading-day")(is_trading_day)
