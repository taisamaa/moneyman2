"""S&P 500 / Dow / Nasdaq closes from FRED (services/market_index_service.py). FRED is never reached from a test."""
from datetime import date, datetime, timedelta, timezone

import pytest

from services import market_index_service as mi

T0 = datetime(2026, 10, 6, 15, 0, tzinfo=timezone.utc)


def _csv(name, rows):
    return "observation_date," + name + "\n" + "\n".join(f"{d},{v}" for d, v in rows) + "\n"


_ROWS = {
    "SP500": [("2026-09-29", "7700.00"), ("2026-10-01", "7750.50"), ("2026-10-02", "7722.72"), ("2026-10-05", "7773.95")],
    "DJIA": [("2026-09-29", "51000.0"), ("2026-10-01", "51100.0"), ("2026-10-02", "51176.96"), ("2026-10-05", "51267.90")],
    "NASDAQCOM": [("2026-09-29", "27000.0"), ("2026-10-01", "27100.0"), ("2026-10-02", "27190.86"), ("2026-10-05", "27477.31")],
}


@pytest.fixture
def fred(monkeypatch):
    state = {"calls": [], "down": False, "now": T0, "rows": dict(_ROWS)}
    def fetch(series, start):
        state["calls"].append((series, start))
        if state["down"]:
            raise OSError("no route to fred")
        return _csv(series, state["rows"][series])
    monkeypatch.setattr(mi, "_fetch_csv", fetch)
    monkeypatch.setattr(mi, "_now", lambda: state["now"])
    return state


def test_parse_skips_the_header_and_the_days_with_no_close():
    text = _csv("SP500", [("2026-01-01", "."), ("2026-01-02", "6900.10"), ("2026-01-05", "6910.2"), ("2026-01-06", "")])
    assert mi.parse_series(text) == [["2026-01-02", 6900.10], ["2026-01-05", 6910.2]]


def test_all_three_series_come_back_with_a_citation_and_the_caveats_the_chart_must_show(db, fred):
    out = mi.get_indices(db)
    assert [s["key"] for s in out["series"]] == ["sp500", "dow", "nasdaq"]
    assert out["series"][0]["points"][-1] == ["2026-10-05", 7773.95]
    assert out["as_of"] == "2026-10-05" and out["stale"] is False
    assert "FRED" in out["source"]
    assert any("dividends" in n for n in out["notes"]) and any("Composite" in n for n in out["notes"])


def test_a_date_window_is_applied_and_asking_for_more_history_than_is_kept_says_so(db, fred):
    out = mi.get_indices(db, start=date(2026, 10, 1), end=date(2026, 10, 2))
    assert [p[0] for p in out["series"][0]["points"]] == ["2026-10-01", "2026-10-02"]
    assert out["truncated"] is False
    assert mi.get_indices(db, start=date(2015, 1, 1))["truncated"] is True


def test_fred_is_asked_once_and_then_the_cache_serves_for_six_hours(db, fred):
    mi.get_indices(db)
    first = len(fred["calls"])
    assert first == 3                                     # one request per index
    fred["now"] = T0 + timedelta(hours=5)
    mi.get_indices(db)
    assert len(fred["calls"]) == first
    fred["now"] = T0 + timedelta(hours=7)
    mi.get_indices(db)
    assert len(fred["calls"]) == first * 2


def test_the_five_year_window_is_what_is_requested(db, fred):
    mi.get_indices(db)
    start = fred["calls"][0][1]
    assert abs((T0.date() - start).days - 365 * mi.KEEP_YEARS) <= 1


def test_if_fred_is_down_the_last_good_values_are_served_and_marked_stale_after_five_days(db, fred):
    mi.get_indices(db)
    fred["down"] = True
    fred["now"] = T0 + timedelta(hours=8)
    out = mi.get_indices(db)
    assert out["series"][0]["points"][-1][0] == "2026-10-05" and out["stale"] is False
    fred["now"] = T0 + timedelta(days=6)
    assert mi.get_indices(db)["stale"] is True


def test_with_nothing_cached_and_fred_down_there_is_no_series_never_an_invented_one(db, fred):
    fred["down"] = True
    out = mi.get_indices(db)
    assert out["series"] is None and out["as_of"] is None and out["stale"] is True and "FRED" in out["source"]


def test_an_offline_server_is_not_asked_again_on_every_request(db, fred):
    fred["down"] = True
    mi.get_indices(db)
    n = len(fred["calls"])
    fred["now"] = T0 + timedelta(minutes=20)
    mi.get_indices(db)
    assert len(fred["calls"]) == n                        # the failed attempt is remembered for an hour
    fred["now"] = T0 + timedelta(minutes=70)
    mi.get_indices(db)
    assert len(fred["calls"]) > n


def test_one_series_failing_means_no_partial_cache_that_would_mislead_a_comparison(db, fred):
    fred["rows"]["DJIA"] = []                              # an empty answer for one index
    out = mi.get_indices(db)
    assert out["series"] is None


def test_the_endpoint_returns_the_same_thing(client, fred):
    body = client.get("/api/market/indices", params={"start": "2026-10-01"}).json()
    assert body["series"][1]["key"] == "dow" and body["series"][1]["points"][0][0] == "2026-10-01"
