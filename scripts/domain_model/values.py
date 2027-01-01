"""Runtime values: exact decimals, dates and instants. No floating point."""

from __future__ import annotations

import datetime
import re
from typing import Optional

_DECIMAL = re.compile(r"^(-?)(0|[1-9][0-9]*)\.([0-9]+)\Z")
_INSTANT = re.compile(r"^([0-9]{4}-[0-9]{2}-[0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z\Z")


class Dec:
    """An exact decimal: ``units`` divided by ten to the power ``scale``."""

    __slots__ = ("units", "scale")

    def __init__(self, units: int, scale: int) -> None:
        while scale > 0 and units % 10 == 0:
            units //= 10
            scale -= 1
        self.units = units
        self.scale = scale

    @staticmethod
    def parse(text: object) -> Optional["Dec"]:
        match = _DECIMAL.match(text) if isinstance(text, str) else None
        if not match:
            return None
        sign, whole, fraction = match.groups()
        units = int(whole + fraction)
        return Dec(-units if sign else units, len(fraction))

    def _aligned(self, other: "Dec"):
        scale = max(self.scale, other.scale)
        return self.units * 10 ** (scale - self.scale), other.units * 10 ** (scale - other.scale), scale

    def __add__(self, other: "Dec") -> "Dec":
        left, right, scale = self._aligned(other)
        return Dec(left + right, scale)

    def __sub__(self, other: "Dec") -> "Dec":
        left, right, scale = self._aligned(other)
        return Dec(left - right, scale)

    def __mul__(self, other: "Dec") -> "Dec":
        return Dec(self.units * other.units, self.scale + other.scale)

    def __neg__(self) -> "Dec":
        return Dec(-self.units, self.scale)

    def __eq__(self, other: object) -> bool:
        return isinstance(other, Dec) and (self.units, self.scale) == (other.units, other.scale)

    def __hash__(self) -> int:
        return hash((self.units, self.scale))

    def __lt__(self, other: "Dec") -> bool:
        left, right, _ = self._aligned(other)
        return left < right

    def __le__(self, other: "Dec") -> bool:
        return self == other or self < other

    def __gt__(self, other: "Dec") -> bool:
        return other < self

    def __ge__(self, other: "Dec") -> bool:
        return self == other or other < self

    def __str__(self) -> str:
        digits = str(abs(self.units)).rjust(self.scale + 1, "0")
        sign = "-" if self.units < 0 else ""
        if self.scale == 0:
            return sign + digits + ".0"
        return sign + digits[: -self.scale] + "." + digits[-self.scale:]


def parse_date(text: object) -> Optional[datetime.date]:
    if not isinstance(text, str) or not re.match(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}\Z", text):
        return None
    try:
        return datetime.date(int(text[0:4]), int(text[5:7]), int(text[8:10]))
    except ValueError:
        return None


def parse_instant(text: object) -> Optional[str]:
    """An instant is kept as its text: the fixed UTC form sorts in time order."""
    match = _INSTANT.match(text) if isinstance(text, str) else None
    if not match or parse_date(match.group(1)) is None:
        return None
    hour, minute, second = (int(match.group(i)) for i in (2, 3, 4))
    if hour > 23 or minute > 59 or second > 59:
        return None
    return text
