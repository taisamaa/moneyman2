"""Who is acting, and in which ledger.

Every request that touches financial data runs against exactly one LEDGER the
caller is a member of (see services/ledger_service.resolve_scope). Services
take a `Scope` instead of a bare user id so that "which ledger" is always an
explicit argument: ownership and visibility are decided by `ledger_id`, and
`user_id` is only the acting user (audit trail, personal settings). A
function that forgets the ledger fails loudly at the call site instead of
silently reading another ledger's data.
"""
from dataclasses import dataclass


@dataclass(frozen=True)
class Scope:
    user_id: int
    ledger_id: int
