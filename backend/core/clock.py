"""The server's idea of "today" (v0.13.3).

A Docker container runs in UTC unless told otherwise, so late in the evening in the Americas the server's date is already tomorrow's and
a new month starts there hours early (the app said "December" while the member's phone still said November). Everything that needs
"today" or "this month" asks here, and the answer follows the `TZ` environment variable (an IANA name such as `America/Los_Angeles`,
set in `.env` and passed through by the compose files). Unset or unknown means UTC, with a warning in the log for an unknown name.
`GET /api/version` reports the zone and the date it produces so the app can tell the member when it disagrees with their phone.
"""
import logging
import os
from datetime import date, datetime, timezone, tzinfo
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

log = logging.getLogger(__name__)
_warned: set = set()


def zone_name() -> str:
    """The configured zone's name, or "UTC" when `TZ` is unset or not a zone this machine knows."""
    name = (os.environ.get("TZ") or "").strip()
    if not name:
        return "UTC"
    try:
        ZoneInfo(name)
        return name
    except (ZoneInfoNotFoundError, ValueError, OSError):
        if name not in _warned:
            _warned.add(name)
            log.warning("TZ=%r is not a known time zone; using UTC. Use a name like America/Los_Angeles.", name)
        return "UTC"


def zone() -> tzinfo:
    name = zone_name()
    return timezone.utc if name == "UTC" else ZoneInfo(name)


def now() -> datetime:
    """The current moment in the server's zone (timezone-aware)."""
    return datetime.now(zone())


def today() -> date:
    """Today's date in the server's zone."""
    return now().date()
