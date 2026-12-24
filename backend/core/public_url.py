"""The address emailed links point at. PUBLIC_BASE_URL when it is set; otherwise the Host header of the request, which a caller can
forge (it would let someone get a genuine reset email whose link goes to their own server), hence the warning."""
import logging

from fastapi import Request

from core import config

logger = logging.getLogger(__name__)
_warned = False


def base_url(request: Request) -> str:
    global _warned
    if config.PUBLIC_BASE_URL:
        return config.PUBLIC_BASE_URL
    if not _warned:
        _warned = True
        logger.warning(
            "PUBLIC_BASE_URL is not set, so emailed invite and password-reset links are built from the request's Host header, "
            "which can be forged. Set PUBLIC_BASE_URL to this server's address (e.g. https://money.example.com)."
        )
    return str(request.base_url).rstrip("/")


def configured_base_url() -> str | None:
    """PUBLIC_BASE_URL only, or None when the operator hasn't set it. For links that hand out a credential (password reset):
    those must never be built from a request header, so the caller declines to send when this is None."""
    return config.PUBLIC_BASE_URL or None
