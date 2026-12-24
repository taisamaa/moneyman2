"""Minimal in-process rate limiters for this app's unauthenticated routes:
the invite routes (GET/POST /api/auth/invites/{token}...) and the login
routes (POST /api/auth/login, /api/auth/login/mfa). Not a general-purpose
solution (single-process only, resets on restart, no distributed
coordination) — deliberately small, scoped to bounding brute force against
invite tokens / passwords / TOTP codes rather than a full auth-wide overhaul.
"""
import ipaddress
import logging
import threading
import time
from collections import defaultdict, deque

from fastapi import HTTPException, Request, status

logger = logging.getLogger(__name__)

_SWEEP_EVERY_SECONDS = 60.0


class SlidingWindowLimiter:
    def __init__(self, max_requests: int, window_seconds: float):
        self.max_requests = max_requests
        self.window_seconds = window_seconds
        self._hits: dict[str, deque] = defaultdict(deque)
        self._lock = threading.Lock()
        self._last_sweep = time.monotonic()

    def _sweep(self, now: float) -> None:
        """Forget keys whose every hit has aged out, so the table doesn't grow with each distinct caller for ever."""
        if now - self._last_sweep < _SWEEP_EVERY_SECONDS:
            return
        self._last_sweep = now
        for key in [k for k, h in self._hits.items() if not h or now - h[-1] > self.window_seconds]:
            del self._hits[key]

    def check(self, key: str) -> None:
        now = time.monotonic()
        with self._lock:
            self._sweep(now)
            hits = self._hits[key]
            while hits and now - hits[0] > self.window_seconds:
                hits.popleft()
            if len(hits) >= self.max_requests:
                raise HTTPException(
                    status.HTTP_429_TOO_MANY_REQUESTS,
                    "Too many requests — try again in a minute.",
                )
            hits.append(now)


class FailureLimiter:
    """Locks a key (a username, an MFA challenge's user) out for a while after too many FAILED attempts. Unlike the per-IP
    limiter, successes don't count, and it follows the account rather than the address, so guessing one account's password from
    many addresses is slowed too. A correct sign-in clears the count. Trade-off, accepted: someone who knows a username can lock
    that account out for `window_seconds`; the lock only ever delays sign-in, it never reveals or changes anything."""

    def __init__(self, max_failures: int, window_seconds: float):
        self.max_failures = max_failures
        self.window_seconds = window_seconds
        self._fails: dict[str, deque] = defaultdict(deque)
        self._lock = threading.Lock()
        self._last_sweep = time.monotonic()

    def _trim(self, key: str, now: float) -> deque:
        hits = self._fails[key]
        while hits and now - hits[0] > self.window_seconds:
            hits.popleft()
        return hits

    def check(self, key: str) -> None:
        now = time.monotonic()
        with self._lock:
            if now - self._last_sweep >= _SWEEP_EVERY_SECONDS:
                self._last_sweep = now
                for k in [k for k, h in self._fails.items() if not h or now - h[-1] > self.window_seconds]:
                    del self._fails[k]
            hits = self._trim(key, now)
            if len(hits) >= self.max_failures:
                wait = max(1, int(self.window_seconds - (now - hits[0])))
                raise HTTPException(
                    status.HTTP_429_TOO_MANY_REQUESTS,
                    f"Too many failed attempts — try again in {max(1, round(wait / 60))} minute(s).",
                    headers={"Retry-After": str(wait)},
                )

    def record_failure(self, key: str) -> None:
        with self._lock:
            self._fails[key].append(time.monotonic())

    def reset(self, key: str) -> None:
        with self._lock:
            self._fails.pop(key, None)


_invite_limiter = SlidingWindowLimiter(max_requests=10, window_seconds=60)


def client_ip(request: Request) -> str:
    """The caller's address. Behind a reverse proxy this is the proxy's address unless uvicorn is told which proxies to trust
    (FORWARDED_ALLOW_IPS, see docs/INSTALLATION.md); it is deliberately NOT read from X-Forwarded-For here, because anyone
    could send that header and so dodge the limit."""
    host = request.client.host if request.client else "unknown"
    _warn_if_proxy_untrusted(request, host)
    return host


_proxy_warned = False


def _warn_if_proxy_untrusted(request: Request, host: str) -> None:
    """A request that carries X-Forwarded-For but whose socket peer is a private/loopback address is almost certainly behind a
    reverse proxy that uvicorn is not trusting, so every caller shares the proxy's address and one caller's traffic can use up
    everybody's limit. Say so, once, loudly."""
    global _proxy_warned
    if _proxy_warned or "x-forwarded-for" not in request.headers:
        return
    try:
        peer = ipaddress.ip_address(host)
    except ValueError:
        return
    if peer.is_private or peer.is_loopback:
        _proxy_warned = True
        logger.error(
            "Requests are arriving with X-Forwarded-For from %s, which uvicorn is not trusting, so every caller shares that "
            "address for rate limiting and one caller can lock everyone out. Set FORWARDED_ALLOW_IPS to the reverse proxy's "
            "address (docs/INSTALLATION.md).", host,
        )


def rate_limit_invite_routes(request: Request) -> None:
    _invite_limiter.check(client_ip(request))


# Shared between /login and /login/mfa (not two separate budgets) — a
# credential-stuffing or TOTP-guessing attacker works both steps of the same
# flow, so they should draw from one pool per source IP. Higher ceiling than
# the invite limiter since a household of legitimate users sharing one NAT'd
# IP (and mistyping a password or TOTP code a few times) is a normal case
# here, not just an edge case.
_login_limiter = SlidingWindowLimiter(max_requests=20, window_seconds=60)


def rate_limit_login_routes(request: Request) -> None:
    _login_limiter.check(client_ip(request))


# The password-reset routes each draw from their OWN budget, not the login pool: otherwise anyone could burn the sign-in
# allowance for a whole address (and, behind a proxy that is not trusted, for EVERYONE) just by hitting the cheap status route
# 20 times a minute, which would lock every user out of signing in.
_forgot_password_limiter = SlidingWindowLimiter(max_requests=5, window_seconds=60)
_reset_status_limiter = SlidingWindowLimiter(max_requests=20, window_seconds=60)
_reset_submit_limiter = SlidingWindowLimiter(max_requests=10, window_seconds=60)

# Every per-address limiter, so tests (and anything else that needs a clean slate) can reach all of them.
ALL_ADDRESS_LIMITERS = (
    _login_limiter, _invite_limiter, _forgot_password_limiter, _reset_status_limiter, _reset_submit_limiter,
)


def rate_limit_forgot_password_routes(request: Request) -> None:
    _forgot_password_limiter.check(client_ip(request))


def rate_limit_reset_status_routes(request: Request) -> None:
    _reset_status_limiter.check(client_ip(request))


def rate_limit_reset_submit_routes(request: Request) -> None:
    _reset_submit_limiter.check(client_ip(request))


# Per account, on top of the per-address limit above: 10 wrong passwords (or 10 wrong second-step codes) lock that account's
# sign-in for 15 minutes. The two flows have separate counts.
login_failures = FailureLimiter(max_failures=10, window_seconds=15 * 60)
mfa_failures = FailureLimiter(max_failures=10, window_seconds=15 * 60)
