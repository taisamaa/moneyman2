"""Keeps every bank link healthy, and says so honestly when it is not.

What this does, in the order a bank experiences it:

1. **Sync, tracked.** ``sync_item_tracked`` wraps a normal sync: success marks the bank healthy, failure is classified
   (``core/plaid_errors.py``) and stored with a retry time, so nothing fails silently and nothing is retried in a hurry.
2. **Retry by itself.** A transient failure (bank down, Plaid slow, our network) is retried with a growing delay, 5 minutes up to 6 hours.
   The member only hears about it if it lasts a day.
3. **Heal by itself.** A bank waiting for the member is not synced again (that only hammers the bank). It is *probed* every few hours with
   Plaid's cheap ``item/get``; if Plaid reports it healthy again, it is synced at once and goes back to healthy without anyone doing anything.
4. **Warn before it breaks.** The probe also reads when the bank's access to the login ends, so the app can ask for a re-confirmation two
   weeks ahead instead of after the bank stops answering.
5. **Repair in place.** When the member must act, ``repair_link_token`` gives Plaid Link's update mode on the *same* bank link, so no
   new connection is used up and nothing is re-imported; ``complete_repair`` checks it worked and syncs straight away.

All times are naive UTC, like the rest of the columns on a bank link.
"""
from __future__ import annotations

import logging
import threading
from datetime import datetime, timedelta, timezone
from typing import Callable, Optional

import plaid
from plaid.model.item_get_request import ItemGetRequest
from sqlalchemy.orm import Session

from core import plaid_crypto
from core import plaid_errors as pe
from core.database import SessionLocal
from core.plaid_client import get_plaid_client_for_item
from models.plaid_item import PlaidItemEventModel, PlaidItemModel

logger = logging.getLogger(__name__)

EVENTS_KEPT = 50
EXPIRY_WARNING = timedelta(days=14)   # ask for a re-confirmation this long before the bank's access ends
CHECK_EVERY = timedelta(hours=12)     # how often a healthy bank is asked Plaid for its own state (consent date, hidden errors)
STALE_AFTER = timedelta(hours=48)     # "healthy" but nothing has synced for this long is shown as stale

# Health states in which a sync is pointless until the member (or the admin) acts: the bank is probed instead.
_WAITING = (pe.NEEDS_LOGIN, pe.CONFIG)

_run_lock = threading.Lock()


def utcnow() -> datetime:
    return datetime.now(timezone.utc).replace(tzinfo=None)


# ---------------------------------------------------------------------------------------------------------------------------------
# State changes
# ---------------------------------------------------------------------------------------------------------------------------------

def _trim(db: Session, item_id: int) -> None:
    keep = [r[0] for r in db.query(PlaidItemEventModel.id).filter(PlaidItemEventModel.item_id == item_id)
            .order_by(PlaidItemEventModel.id.desc()).limit(EVENTS_KEPT).all()]
    if len(keep) == EVENTS_KEPT:
        db.query(PlaidItemEventModel).filter(PlaidItemEventModel.item_id == item_id, ~PlaidItemEventModel.id.in_(keep)).delete(
            synchronize_session=False)


def add_event(db: Session, item: PlaidItemModel, kind: str, code: Optional[str] = None, message: Optional[str] = None,
              now: Optional[datetime] = None) -> None:
    db.add(PlaidItemEventModel(item_id=item.id, kind=kind, code=code, message=(message or "")[:300] or None,
                               created_at=now or utcnow()))
    db.flush()
    _trim(db, item.id)


def _within_expiry_window(item: PlaidItemModel, now: datetime) -> bool:
    return item.consent_expires_at is not None and now >= item.consent_expires_at - EXPIRY_WARNING


def record_success(db: Session, item: PlaidItemModel, now: Optional[datetime] = None) -> None:
    """Plaid answered this bank properly: clear the failure run and any scheduled retry."""
    now = now or utcnow()
    was_bad = item.health not in (pe.HEALTHY, pe.EXPIRING) or (item.failure_count or 0) > 0
    previous = item.error_code
    item.failure_count = 0
    item.first_failed_at = None
    item.next_retry_at = None
    item.error_code = None
    item.last_error = None
    item.status = "active"
    item.last_success_at = now
    item.health = pe.EXPIRING if _within_expiry_window(item, now) else pe.HEALTHY
    if was_bad:
        add_event(db, item, "recovered", previous, "Connected again.", now)


def _apply_failure(db: Session, item: PlaidItemModel, code: str, technical: str, now: datetime,
                   rng=None) -> pe.Classified:
    g = pe.guidance_for(code)
    prev_code, prev_health = item.error_code, item.health
    item.failure_count = (item.failure_count or 0) + 1
    if item.first_failed_at is None:
        item.first_failed_at = now
    item.error_code = code
    item.health = g.health
    # `status` and `last_error` keep their old meaning for older code: anything not fine is "error", with the technical text.
    item.status = "error"
    item.last_error = (technical or g.title)[:1000]
    if g.auto_retry:
        item.next_retry_at = now + pe.backoff(item.failure_count, rng)
    elif g.health in _WAITING:
        item.next_retry_at = now + pe.PROBE_EVERY
    else:
        item.next_retry_at = None  # revoked: nothing to retry, a new link is the only way
    if (code, g.health) != (prev_code, prev_health):
        add_event(db, item, "failed", code, technical or g.title, now)
    return pe.Classified(code, g, technical)


def record_failure(db: Session, item: PlaidItemModel, exc: BaseException, now: Optional[datetime] = None, rng=None) -> pe.Classified:
    c = pe.classify(exc)
    technical = f"{c.code}: {c.message}" if c.message else c.code
    _apply_failure(db, item, c.code, technical, now or utcnow(), rng)
    return c


# ---------------------------------------------------------------------------------------------------------------------------------
# Asking Plaid for the bank's own state
# ---------------------------------------------------------------------------------------------------------------------------------

def _item_get(db: Session, item: PlaidItemModel) -> dict:
    client = get_plaid_client_for_item(db, item)
    response = client.item_get(ItemGetRequest(access_token=plaid_crypto.decrypt_token(item.access_token_encrypted)))
    return response["item"]


def _as_naive_utc(value) -> Optional[datetime]:
    if value is None:
        return None
    if isinstance(value, str):
        try:
            value = datetime.fromisoformat(value.replace("Z", "+00:00"))
        except ValueError:
            return None
    if value.tzinfo is not None:
        value = value.astimezone(timezone.utc).replace(tzinfo=None)
    return value


def probe(db: Session, item: PlaidItemModel, now: Optional[datetime] = None, rng=None, quiet: bool = False) -> str:
    """Look at the bank through ``item/get`` without syncing. Returns what was found:

    ``"error"``    Plaid reports a problem on the bank (recorded like any failure),
    ``"clear"``    no problem reported (a bank that was waiting is queued to sync at once),
    ``"unreachable"`` we could not ask (our network, Plaid down): nothing is changed, the bank is simply asked again later.
    """
    now = now or utcnow()
    try:
        info = _item_get(db, item)
    except Exception as exc:  # noqa: BLE001
        c = pe.classify(exc)
        if c.guidance.health in (pe.REVOKED, pe.CONFIG):
            # `item/get` itself says the link or the keys are bad: that is a real finding, not an unreachable Plaid.
            _apply_failure(db, item, c.code, f"{c.code}: {c.message}", now, rng)
            item.last_checked_at = now
            return "error"
        logger.info("item/get for Plaid item %s unreachable (%s)", item.id, c.code)
        return "unreachable"

    item.last_checked_at = now
    item.consent_expires_at = _as_naive_utc(info.get("consent_expiration_time"))
    error = info.get("error")
    if error:
        code = (error.get("error_code") if hasattr(error, "get") else None) or "UNKNOWN"
        message = (error.get("error_message") if hasattr(error, "get") else "") or ""
        _apply_failure(db, item, str(code).upper(), f"{code}: {message}", now, rng)
        return "error"
    if item.health in _WAITING or item.health == pe.DELAYED and item.failure_count:
        # Plaid no longer reports a problem. Do not trust that until a sync works: queue one now. Keeping `health` as it was means the
        # app still shows the truth until the sync succeeds.
        item.next_retry_at = now
        if not quiet:
            add_event(db, item, "probe", item.error_code, "Plaid no longer reports a problem; syncing to confirm.", now)
        return "clear"
    if _within_expiry_window(item, now) and item.health == pe.HEALTHY:
        item.health = pe.EXPIRING
        add_event(db, item, "expiring", "PENDING_EXPIRATION", f"Access ends {item.consent_expires_at:%Y-%m-%d}.", now)
    elif item.health == pe.EXPIRING and not _within_expiry_window(item, now):
        item.health = pe.HEALTHY  # the member re-confirmed, so the date moved out
    return "clear"


def should_act(item: PlaidItemModel, now: datetime) -> str:
    """What the scheduler should do with this bank right now: ``sync``, ``probe`` or ``skip``."""
    if item.status == "disconnected" or not item.access_token_encrypted or item.health == pe.REVOKED:
        return "skip"
    due = item.next_retry_at is None or item.next_retry_at <= now
    if item.health in _WAITING:
        return "probe" if due else "skip"
    return "sync" if due else "skip"


# ---------------------------------------------------------------------------------------------------------------------------------
# Syncing with the bookkeeping
# ---------------------------------------------------------------------------------------------------------------------------------

def sync_item_tracked(db: Session, item: PlaidItemModel, now: Optional[datetime] = None, sync: Optional[Callable] = None) -> dict:
    """``plaid_sync_service.sync_item`` plus the health bookkeeping. Raises the original error after recording it."""
    from services import plaid_sync_service  # imported here: plaid_sync_service's scheduler entry point calls back into this module
    run = sync or plaid_sync_service.sync_item
    try:
        result = run(db, item)
    except Exception as exc:
        db.rollback()
        record_failure(db, item, exc, now)
        db.commit()
        raise
    record_success(db, item, now)
    db.commit()
    return result


def run_due_items(now: Optional[datetime] = None) -> dict:
    """The scheduler's job: act on every bank that is due. One bank can never stop the rest, and two runs never overlap."""
    if not _run_lock.acquire(blocking=False):
        logger.info("Plaid sync still running from the previous interval; skipping this one")
        return {"skipped": True}
    summary = {"synced": 0, "probed": 0, "healed": 0, "failed": 0, "skipped": 0}
    try:
        db = SessionLocal()
        try:
            ids = [r[0] for r in db.query(PlaidItemModel.id).filter(PlaidItemModel.status != "disconnected").all()]
        finally:
            db.close()
        for item_id in ids:
            when = now or utcnow()
            item_db = SessionLocal()
            try:
                item = item_db.query(PlaidItemModel).filter(PlaidItemModel.id == item_id).first()
                if item is None:
                    continue
                action = should_act(item, when)
                if action == "skip":
                    summary["skipped"] += 1
                    continue
                if action == "probe":
                    summary["probed"] += 1
                    found = probe(item_db, item, when)
                    item_db.commit()
                    if found != "clear":
                        continue
                    action = "sync"
                elif item.last_checked_at is None or when - item.last_checked_at >= CHECK_EVERY:
                    # A healthy bank gets a look at its own state now and then: it catches a hidden error and the consent date.
                    found = probe(item_db, item, when)
                    item_db.commit()
                    if found == "error" and not pe.guidance_for(item.error_code).auto_retry:
                        summary["failed"] += 1
                        continue
                try:
                    sync_item_tracked(item_db, item, when)
                    summary["synced"] += 1
                except Exception as exc:  # noqa: BLE001 — already recorded; never let one bank stop the rest
                    summary["failed"] += 1
                    logger.warning("Plaid sync FAILED for item %s (%s): %s", item_id, item.institution_name, exc)
            except Exception:  # noqa: BLE001
                logger.exception("Unexpected failure handling Plaid item %s", item_id)
                item_db.rollback()
            finally:
                item_db.close()
    finally:
        _run_lock.release()
    return summary


# ---------------------------------------------------------------------------------------------------------------------------------
# What the app is shown
# ---------------------------------------------------------------------------------------------------------------------------------

def describe(item: PlaidItemModel, now: Optional[datetime] = None) -> dict:
    """Everything the app needs to show a bank's state: the state, a plain title and cause, the steps, and which button applies."""
    now = now or utcnow()
    if item.status == "disconnected":
        health, title, what = pe.DISCONNECTED, "Disconnected", "This bank is no longer connected. Your accounts and history are kept."
        steps = ("Tap Connect again to link it once more. MoneyMan re-attaches your existing accounts and skips what it already has.",)
        action, auto = pe.ACTION_RELINK, False
        attention = False
    elif item.health == pe.HEALTHY:
        health, title, what, steps, action, auto = pe.HEALTHY, "Connected", "Syncing normally.", (), pe.ACTION_NONE, False
        attention = False
    elif item.health == pe.EXPIRING:
        g = pe.guidance_for("PENDING_EXPIRATION")
        health, title, what, steps, action, auto = g.health, g.title, g.what, g.steps, g.action, False
        attention = True
    else:
        g = pe.guidance_for(item.error_code)
        # The stored health decides the state; the code only chooses the wording (an unlisted code under `delayed` reads as a retry).
        health, title, what, steps, action, auto = item.health, g.title, g.what, g.steps, g.action, g.auto_retry
        attention = (
            item.health != pe.DELAYED
            or (item.first_failed_at is not None and now - item.first_failed_at >= pe.ESCALATE_AFTER)
        )
    stale = (
        item.status != "disconnected"
        and item.health in (pe.HEALTHY, pe.EXPIRING)
        and item.last_success_at is not None
        and now - item.last_success_at >= STALE_AFTER
    )
    return {
        "health": health,
        "health_title": title,
        "health_what": what,
        "health_steps": list(steps),
        "action": action,
        "auto_retry": auto,
        "attention": attention or stale,
        "stale": stale,
        "error_code": item.error_code,
        "failure_count": item.failure_count or 0,
        "next_retry_at": item.next_retry_at,
        "last_success_at": item.last_success_at,
        "consent_expires_at": item.consent_expires_at,
        "first_failed_at": item.first_failed_at,
    }


def item_view(item: PlaidItemModel, now: Optional[datetime] = None) -> dict:
    """A bank link as the API returns it: its own columns plus the described health."""
    base = {
        "id": item.id,
        "institution_id": item.institution_id,
        "institution_name": item.institution_name,
        "status": item.status,
        "purpose": item.purpose,
        "last_sync_at": item.last_sync_at,
        "last_error": item.last_error,
        "investments_status": item.investments_status,
        "investments_error": item.investments_error,
        "last_investments_sync_at": item.last_investments_sync_at,
    }
    base.update(describe(item, now))
    return base


def list_events(db: Session, item_id: int, limit: int = EVENTS_KEPT):
    return (db.query(PlaidItemEventModel).filter(PlaidItemEventModel.item_id == item_id)
            .order_by(PlaidItemEventModel.id.desc()).limit(limit).all())


def event_view(event: PlaidItemEventModel) -> dict:
    """An event as the API returns it, with a plain title for its code where there is one."""
    title = pe.guidance_for(event.code).title if event.code and event.kind in ("failed", "probe", "expiring", "repaired", "recovered") else None
    return {"id": event.id, "created_at": event.created_at, "kind": event.kind, "code": event.code, "message": event.message, "title": title}
