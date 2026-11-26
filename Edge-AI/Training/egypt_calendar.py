"""Run 4 — Egyptian calendar helpers (computed, never hard-coded).

* Ramadan: Hijri month 9 from the Umm al-Qura calendar (`hijridate`). Egypt's
  Dar al-Ifta announces the start after moon sighting / calculation, so the
  real first day can differ by +-1 day (documented limitation).
* Sunset (iftar), dawn (suhoor end, approx. Fajr = astronomical dawn at 19.5 deg
  depression, the Egyptian General Authority of Survey convention) from `astral`
  for the configured coordinates, in Africa/Cairo local time (IANA tz database).
* Weekend: Friday and Saturday.
"""
from __future__ import annotations

from datetime import date, datetime, timedelta
from functools import lru_cache
from zoneinfo import ZoneInfo

from astral import LocationInfo, Observer
from astral.sun import dawn, sunset
from hijridate import Gregorian

CAIRO_TZ = ZoneInfo("Africa/Cairo")
FAJR_DEPRESSION_DEG = 19.5
WEEKEND = (4, 5)  # Monday = 0 ... Friday = 4, Saturday = 5


def is_weekend(d: date) -> bool:
    return d.weekday() in WEEKEND


@lru_cache(maxsize=4096)
def is_ramadan(d: date) -> bool:
    return Gregorian(d.year, d.month, d.day).to_hijri().month == 9


def ramadan_days(year: int, month: int) -> int:
    d = date(year, month, 1)
    n = 0
    while d.month == month:
        n += is_ramadan(d)
        d += timedelta(days=1)
    return n


@lru_cache(maxsize=4096)
def sun_times(d: date, lat: float = 30.04, lon: float = 31.24) -> tuple[float, float]:
    """(fajr_hour, sunset_hour) as local decimal hours (Africa/Cairo, DST aware)."""
    obs = Observer(latitude=lat, longitude=lon)
    ss = sunset(obs, date=d, tzinfo=CAIRO_TZ)
    fj = dawn(obs, date=d, tzinfo=CAIRO_TZ, depression=FAJR_DEPRESSION_DEG)
    h = lambda t: t.hour + t.minute / 60 + t.second / 3600  # noqa: E731
    return h(fj), h(ss)


def location(lat: float, lon: float) -> LocationInfo:
    return LocationInfo("site", "Egypt", "Africa/Cairo", lat, lon)


def utc_offset_hours(local_naive: datetime) -> float:
    return local_naive.replace(tzinfo=CAIRO_TZ).utcoffset().total_seconds() / 3600
