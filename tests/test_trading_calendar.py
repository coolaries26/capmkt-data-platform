from datetime import date
from pathlib import Path

import pytest

from capmkt_data_platform.trading_calendar import (
    HOLIDAY,
    SPECIAL_SESSION,
    ListedDay,
    build_rows,
    read_holidays,
)

REAL_FILE = Path(__file__).resolve().parents[1] / "config" / "nse_holidays.csv"
TODAY = date(2026, 12, 10)  # a Thursday


def listed(*items):
    return [ListedDay(d, kind, "test", "ref") for d, kind in items]


def row(report, day):
    return next(r for r in report.rows if r.cal_date == day)


def test_plain_weekday_is_a_trading_day_and_weekend_is_closed():
    report = build_rows(
        date(2026, 12, 7),
        date(2026, 12, 13),
        listed((date(2026, 12, 25), HOLIDAY)),
        {},
        TODAY,
    )
    monday, saturday = row(report, date(2026, 12, 7)), row(report, date(2026, 12, 12))
    assert (monday.is_trading_day, monday.source, monday.day) == (
        True,
        "weekday_rule",
        "Monday",
    )
    assert (saturday.is_trading_day, saturday.source, saturday.holiday_desc) == (
        False,
        "weekend",
        "Weekend",
    )


def test_official_holiday_closes_a_weekday():
    report = build_rows(
        date(2026, 12, 24),
        date(2026, 12, 26),
        listed((date(2026, 12, 25), HOLIDAY)),
        {},
        TODAY,
    )
    christmas = row(report, date(2026, 12, 25))
    assert (christmas.is_trading_day, christmas.source) == (False, "official_list")


def test_special_session_opens_a_day_that_would_otherwise_be_closed():
    sunday = date(2026, 11, 8)
    report = build_rows(sunday, sunday, listed((sunday, SPECIAL_SESSION)), {}, TODAY)
    assert row(report, sunday).is_trading_day is True


def test_observed_load_beats_an_official_holiday_and_is_reported_as_a_conflict():
    day = date(2026, 3, 3)
    report = build_rows(day, day, listed((day, HOLIDAY)), {day: "SUCCESS"}, TODAY)
    assert (row(report, day).is_trading_day, row(report, day).source) == (
        True,
        "observed_loaded",
    )
    assert report.conflicts == [day]


def test_old_no_file_closes_a_weekday_and_unlisted_ones_are_flagged():
    day = date(2026, 12, 1)  # Tuesday, not on the list
    report = build_rows(
        day, day, listed((date(2026, 12, 25), HOLIDAY)), {day: "NO_FILE"}, TODAY
    )
    assert (row(report, day).is_trading_day, row(report, day).source) == (
        False,
        "observed_no_file",
    )
    assert report.unlisted_closures == [day]


def test_recent_no_file_is_ignored_because_the_file_may_just_be_late():
    yesterday = date(2026, 12, 9)
    report = build_rows(
        yesterday,
        yesterday,
        listed((date(2026, 12, 25), HOLIDAY)),
        {yesterday: "NO_FILE"},
        TODAY,
    )
    assert row(report, yesterday).is_trading_day is True
    assert report.unlisted_closures == []


def test_no_file_on_a_listed_holiday_keeps_the_official_description_and_is_not_flagged():
    day = date(2026, 12, 25)
    report = build_rows(
        day, day, [ListedDay(day, HOLIDAY, "Christmas", "ref")], {day: "NO_FILE"}, TODAY
    )
    assert row(report, day).holiday_desc == "Christmas"
    assert report.unlisted_closures == []


def test_year_without_an_official_list_is_marked_unverified():
    report = build_rows(
        date(2027, 1, 4),
        date(2027, 1, 4),
        listed((date(2026, 12, 25), HOLIDAY)),
        {},
        TODAY,
    )
    assert row(report, date(2027, 1, 4)).source == "weekday_rule_unverified"
    assert report.years_without_official_list == [2027]


def test_years_with_an_official_list_are_not_reported_as_missing():
    report = build_rows(
        date(2026, 1, 1),
        date(2027, 12, 31),
        listed((date(2026, 12, 25), HOLIDAY)),
        {},
        TODAY,
    )
    assert report.years_without_official_list == [2027]


def test_one_row_per_day_in_the_range():
    report = build_rows(date(2026, 1, 1), date(2026, 12, 31), [], {}, TODAY)
    assert len(report.rows) == 365


def test_start_after_end_is_rejected():
    with pytest.raises(ValueError):
        build_rows(date(2026, 2, 1), date(2026, 1, 1), [], {}, TODAY)


def test_reader_rejects_bad_kind_and_duplicates(tmp_path):
    bad_kind = tmp_path / "a.csv"
    bad_kind.write_text("date,kind,description,reference\n2026-01-26,maybe,x,y\n")
    with pytest.raises(ValueError, match="kind"):
        read_holidays(bad_kind)
    duplicate = tmp_path / "b.csv"
    duplicate.write_text(
        "date,kind,description,reference\n2026-01-26,holiday,x,y\n2026-01-26,holiday,x,y\n"
    )
    with pytest.raises(ValueError, match="duplicate"):
        read_holidays(duplicate)


# ---------------------------------------------------------------------------- the real file
def test_real_holiday_file_is_valid_and_complete_for_two_years():
    items = read_holidays(REAL_FILE)
    years = {item.day.year for item in items}
    assert {2025, 2026} <= years
    assert all(item.reference for item in items), (
        "every entry needs the circular it came from"
    )
    for item in items:
        if item.kind == SPECIAL_SESSION:
            assert "Muhurat" in item.description


def test_real_file_descriptions_agree_with_the_real_weekday():
    for item in read_holidays(REAL_FILE):
        if "falls on a Saturday" in item.description:
            assert item.day.weekday() == 5, item
        if "falls on a Sunday" in item.description:
            assert item.day.weekday() == 6, item


def test_real_file_closes_known_days_and_opens_muhurat_days():
    report = build_rows(
        date(2025, 1, 1), date(2026, 12, 31), read_holidays(REAL_FILE), {}, TODAY
    )
    assert row(report, date(2026, 1, 26)).is_trading_day is False  # Republic Day
    assert (
        row(report, date(2026, 1, 15)).is_trading_day is False
    )  # added after the December list
    assert (
        row(report, date(2025, 10, 21)).is_trading_day is True
    )  # Muhurat session on a Tuesday holiday
    assert (
        row(report, date(2026, 11, 8)).is_trading_day is True
    )  # Muhurat session on a Sunday
    assert row(report, date(2025, 1, 1)).is_trading_day is True
    assert (
        row(report, date(2025, 9, 5)).is_trading_day is True
    )  # equity traded; only currency derivatives closed
