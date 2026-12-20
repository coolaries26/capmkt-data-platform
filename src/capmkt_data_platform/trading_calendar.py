"""Trading calendar: built from the official holiday list and from what the pipeline actually observed.

Stored in ref.trading_calendar (cal_date, is_trading_day, holiday_desc, source, day). For each date the FIRST
matching rule wins:

  1. a SUCCESS load exists for the date           -> trading day   source = observed_loaded
  2. NO_FILE was seen and is old enough           -> closed        source = observed_no_file
     ("old enough" = at least `observe_after_days` ago, so a file that is merely published late is not
      mistaken for a holiday)
  3. the date is in the official holiday file     -> closed (holiday) or trading (special_session)
                                                                   source = official_list
  4. Saturday or Sunday                           -> closed        source = weekend
  5. any other weekday                            -> trading day   source = weekday_rule
                                                     (weekday_rule_unverified when that year has no official list)

Observed facts beat the list on purpose: exchanges add and revoke holidays after the yearly circular. The build
reports every disagreement so you can look at it.

The pure functions here take plain data and touch no database, so they are easy to test.
"""

from __future__ import annotations

import csv

# from typing import Iterable, Mapping
from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from datetime import date, timedelta
from pathlib import Path

HOLIDAY = "holiday"
SPECIAL_SESSION = "special_session"
VALID_KINDS = {HOLIDAY, SPECIAL_SESSION}


@dataclass(frozen=True)
class ListedDay:
    day: date
    kind: str  # holiday | special_session
    description: str
    reference: str


@dataclass(frozen=True)
class CalendarRow:
    cal_date: date
    is_trading_day: bool
    holiday_desc: str | None
    source: str
    day: str  # weekday name


@dataclass
class BuildReport:
    rows: list[CalendarRow]
    unlisted_closures: list[
        date
    ]  # observed NO_FILE on a weekday that the official list does not mention
    conflicts: list[date]  # official list says closed, but a load succeeded
    years_without_official_list: list[int]


def read_holidays(path: Path | str) -> list[ListedDay]:
    """Read config/nse_holidays.csv (columns: date, kind, description, reference)."""
    listed: list[ListedDay] = []
    seen: set[date] = set()
    with open(path, newline="", encoding="utf-8") as handle:
        for number, record in enumerate(csv.DictReader(handle), start=2):
            try:
                day = date.fromisoformat(record["date"].strip())
            except (KeyError, ValueError) as exc:
                raise ValueError(f"{path} line {number}: bad or missing date") from exc
            kind = (record.get("kind") or "").strip()
            if kind not in VALID_KINDS:
                raise ValueError(
                    f"{path} line {number}: kind must be one of {sorted(VALID_KINDS)}, got {kind!r}"
                )
            if day in seen:
                raise ValueError(f"{path} line {number}: duplicate date {day}")
            seen.add(day)
            listed.append(
                ListedDay(
                    day,
                    kind,
                    (record.get("description") or "").strip(),
                    (record.get("reference") or "").strip(),
                )
            )
    return listed


def _each_day(start: date, end: date) -> Iterable[date]:
    current = start
    while current <= end:
        yield current
        current += timedelta(days=1)


def build_rows(
    start: date,
    end: date,
    listed: Iterable[ListedDay],
    observed: Mapping[date, str],
    today: date,
    observe_after_days: int = 2,
) -> BuildReport:
    """Build one CalendarRow per date in [start, end]. `observed` maps a date to 'SUCCESS' or 'NO_FILE'."""
    if start > end:
        raise ValueError("start must not be after end")
    by_date = {item.day: item for item in listed}
    official_years = {item.day.year for item in by_date.values()}
    rows: list[CalendarRow] = []
    unlisted: list[date] = []
    conflicts: list[date] = []
    cutoff = today - timedelta(days=observe_after_days)

    for day in _each_day(start, end):
        name = day.strftime("%A")
        entry = by_date.get(day)
        seen = observed.get(day)
        weekend = day.weekday() >= 5

        if seen == "SUCCESS":
            if entry is not None and entry.kind == HOLIDAY:
                conflicts.append(day)
            rows.append(
                CalendarRow(
                    day,
                    True,
                    entry.description if entry else None,
                    "observed_loaded",
                    name,
                )
            )
        elif seen == "NO_FILE" and day <= cutoff:
            if entry is None and not weekend:
                unlisted.append(day)
            description = (
                entry.description if entry else "No file published by the exchange"
            )
            rows.append(CalendarRow(day, False, description, "observed_no_file", name))
        elif entry is not None:
            rows.append(
                CalendarRow(
                    day,
                    entry.kind == SPECIAL_SESSION,
                    entry.description,
                    "official_list",
                    name,
                )
            )
        elif weekend:
            rows.append(CalendarRow(day, False, "Weekend", "weekend", name))
        else:
            source = (
                "weekday_rule"
                if day.year in official_years
                else "weekday_rule_unverified"
            )
            rows.append(CalendarRow(day, True, None, source, name))

    years_without = sorted(set(range(start.year, end.year + 1)) - official_years)
    return BuildReport(rows, unlisted, conflicts, years_without)


# ------------------------------------------------------------------------------------------ database helpers
OBSERVED_SQL = """
    select trade_date,
           case when bool_or(status = 'SUCCESS') then 'SUCCESS'
                when bool_or(status = 'NO_FILE') then 'NO_FILE' end as seen
    from audit.ingestion_log
    where dataset = %s and trade_date between %s and %s
    group by trade_date
"""

UPSERT_SQL = """
    insert into ref.trading_calendar (cal_date, is_trading_day, holiday_desc, source, day)
    values (%s, %s, %s, %s, %s)
    on conflict (cal_date) do update set
        is_trading_day = excluded.is_trading_day,
        holiday_desc   = excluded.holiday_desc,
        source         = excluded.source,
        day            = excluded.day
"""


def fetch_observed(conn, dataset: str, start: date, end: date) -> dict[date, str]:
    with conn.cursor() as cur:
        cur.execute(OBSERVED_SQL, (dataset, start, end))
        return {trade_date: seen for trade_date, seen in cur.fetchall() if seen}


def upsert_rows(conn, rows: list[CalendarRow]) -> None:
    with conn.cursor() as cur:
        cur.executemany(
            UPSERT_SQL,
            [
                (r.cal_date, r.is_trading_day, r.holiday_desc, r.source, r.day)
                for r in rows
            ],
        )


def lookup(conn, day: date) -> tuple[bool, str | None, str | None] | None:
    """(is_trading_day, holiday_desc, source) for a date, or None if the calendar has no row for it."""
    with conn.cursor() as cur:
        cur.execute(
            "select is_trading_day, holiday_desc, source from ref.trading_calendar where cal_date = %s",
            (day,),
        )
        row = cur.fetchone()
    return (row[0], row[1], row[2]) if row else None
