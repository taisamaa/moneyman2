"""The server's "today" follows the TZ variable (v0.13.3): a container is UTC by default, which put the date a day ahead in the evening."""
from datetime import datetime, timezone

import pytest

from core import clock


def test_unset_or_empty_tz_is_utc(monkeypatch):
    monkeypatch.delenv("TZ", raising=False)
    assert clock.zone_name() == "UTC" and clock.now().utcoffset().total_seconds() == 0
    monkeypatch.setenv("TZ", "  ")
    assert clock.zone_name() == "UTC"


def test_a_named_zone_is_used(monkeypatch):
    monkeypatch.setenv("TZ", "America/Los_Angeles")
    assert clock.zone_name() == "America/Los_Angeles"
    assert clock.now().tzinfo is not None
    # 01:30 UTC on 1 December is still the evening of 30 November in Los Angeles
    moment = datetime(2026, 12, 1, 1, 30, tzinfo=timezone.utc)
    assert moment.astimezone(clock.zone()).date().isoformat() == "2026-11-30"


def test_an_unknown_zone_falls_back_to_utc_and_says_so(monkeypatch, caplog):
    monkeypatch.setenv("TZ", "Not/AZone")
    with caplog.at_level("WARNING"):
        assert clock.zone_name() == "UTC"
    assert "not a known time zone" in caplog.text


@pytest.mark.parametrize("tz", ["UTC", "Asia/Kolkata", "Pacific/Auckland"])
def test_today_is_the_dates_the_zone_says(monkeypatch, tz):
    monkeypatch.setenv("TZ", tz)
    assert clock.today() == clock.now().date()


def test_the_version_endpoint_reports_the_zone_and_date(client, monkeypatch):
    monkeypatch.setenv("TZ", "Asia/Kolkata")
    d = client.get("/api/version").json()
    assert d["timezone"] == "Asia/Kolkata" and d["server_date"] == clock.today().isoformat()
    assert d["name"] == "Modular Ledger Core API"  # unchanged: the app's compatibility probe reads the contract fields only


def test_a_month_starts_when_the_servers_zone_says_not_when_utc_does(monkeypatch, client):
    """The reported bug: late on the 30th in Los Angeles it is already December in UTC."""
    from services import budget_service
    monkeypatch.setattr(clock, "now", lambda: datetime(2026, 11, 30, 17, 30, tzinfo=clock.ZoneInfo("America/Los_Angeles")))
    assert budget_service.month_start(clock.today()).isoformat() == "2026-11-01"


def test_a_bad_tz_does_not_stop_the_scheduler_being_built(monkeypatch):
    """Reported: TZ=Los_Angeles (no Continent/) made APScheduler's tzlocal raise and the server never started."""
    from apscheduler.schedulers.background import BackgroundScheduler
    monkeypatch.setenv("TZ", "Los_Angeles")
    BackgroundScheduler(timezone=clock.zone())  # must not raise
    assert clock.zone_name() == "UTC"
