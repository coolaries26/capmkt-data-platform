from datetime import date

import pytest

from capmkt_data_platform.dates import parse_trade_date


def test_iso_date():
    assert parse_trade_date("2026-11-06") == date(2026, 11, 6)


def test_today_and_yesterday_use_the_given_base_date():
    base = date(2026, 12, 4)
    assert parse_trade_date("today", today=base) == base
    assert parse_trade_date("Yesterday", today=base) == date(2026, 12, 3)


def test_whitespace_is_ignored():
    assert parse_trade_date(" 2026-11-06 ") == date(2026, 11, 6)


@pytest.mark.parametrize("bad", ["06-11-2026", "2026-13-01", "", "tomorrow"])
def test_invalid_values_raise(bad):
    with pytest.raises(ValueError):
        parse_trade_date(bad)
