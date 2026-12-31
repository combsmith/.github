"""Exact decimals, dates and instants."""

import datetime

import pytest

from domain_model.values import Dec, parse_date, parse_instant


@pytest.mark.parametrize("text", ["1", "1.", ".5", "+1.0", "1e3", "1,5", "01.5", "", "abc", 1.5, 15, None])
def test_only_plain_decimal_text_is_a_decimal(text):
    assert Dec.parse(text) is None


def test_decimals_compare_by_value_and_print_one_way():
    assert Dec.parse("12.50") == Dec.parse("12.5")
    assert hash(Dec.parse("12.50")) == hash(Dec.parse("12.5"))
    assert str(Dec.parse("12.50")) == "12.5"
    assert str(Dec.parse("-0.05")) == "-0.05"
    assert str(Dec.parse("7.00")) == "7.0"
    assert Dec.parse("0.0") == Dec.parse("-0.0")


def test_decimal_arithmetic_is_exact_at_any_size():
    big = Dec.parse("123456789012345678901234567890.123456789")
    assert str(big + Dec.parse("0.000000001")) == "123456789012345678901234567890.12345679"
    assert str(big * Dec.parse("10.0")) == "1234567890123456789012345678901.23456789"
    assert str(Dec.parse("1.10") - Dec.parse("2.20")) == "-1.1"
    assert str(-Dec.parse("0.25")) == "-0.25"


def test_decimal_ordering():
    low, high = Dec.parse("1.99"), Dec.parse("2.0")
    assert low < high and low <= high and high > low and high >= low
    assert low <= Dec.parse("1.990") and low >= Dec.parse("1.990")
    assert not high < low and not low > high


@pytest.mark.parametrize("text,ok", [("2026-02-28", True), ("2024-02-29", True), ("2026-02-29", False),
                                     ("2026-13-01", False), ("26-01-01", False), (20260101, False)])
def test_dates_are_real_calendar_dates(text, ok):
    assert (parse_date(text) is not None) is ok
    if ok:
        assert parse_date(text) == datetime.date.fromisoformat(text)


@pytest.mark.parametrize("text,ok", [("2026-02-28T23:59:59Z", True), ("2026-02-28T24:00:00Z", False),
                                     ("2026-02-28T23:60:00Z", False), ("2026-02-28T23:59:60Z", False),
                                     ("2026-02-30T00:00:00Z", False), ("2026-02-28T23:59:59+01:00", False),
                                     ("2026-02-28 23:59:59Z", False), ("2026-02-28T23:59:59Z\n", False),
                                     (None, False)])
def test_instants_are_utc_and_real(text, ok):
    assert parse_instant(text) == (text if ok else None)
