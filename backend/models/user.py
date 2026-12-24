from sqlalchemy import Boolean, Column, DateTime, ForeignKey, Index, Integer, String, text
from sqlalchemy.sql import func

from core.database import Base


class UserModel(Base):
    """A registered account on this backend. Registration is admin-gated —
    only an admin can create new rows here (see services/auth_service.py's
    admin_create_user) — there is no public self-signup endpoint.

    plaid_client_id_encrypted/plaid_secret_encrypted are the user's own Plaid
    developer credentials (see core/plaid_client.py's per-user client
    factory) so each user's bank-Item quota is theirs alone, not shared.
    """

    __tablename__ = "users"

    id = Column(Integer, primary_key=True, index=True)
    username = Column(String, unique=True, nullable=False, index=True)
    email = Column(String, unique=True, nullable=True)
    hashed_password = Column(String, nullable=False)

    is_admin = Column(Boolean, nullable=False, default=False)
    is_active = Column(Boolean, nullable=False, default=True)
    # Set when an admin creates a user with a temp password; cleared on the
    # user's first successful password change.
    must_change_password = Column(Boolean, nullable=False, default=False)
    # Set on every path that sets this user's password (admin-create,
    # invite-accept, self change, admin reset, self-service reset) — the
    # annual password-reminder job's basis, not a general "any field
    # changed" timestamp the way updated_at is.
    password_changed_at = Column(DateTime, nullable=True)
    # Cleared whenever password_changed_at is (re)set, so the reminder job
    # can tell "already reminded this cycle" from "due again" — see
    # services/email_service.py's send_annual_password_reminders.
    password_reminder_sent_at = Column(DateTime, nullable=True)

    mfa_secret_encrypted = Column(String, nullable=True)
    mfa_enabled = Column(Boolean, nullable=False, default=False)
    # The 30-second step of the last authenticator code accepted; a code from that step or earlier is refused (no replay).
    mfa_last_step = Column(Integer, nullable=True)

    plaid_client_id_encrypted = Column(String, nullable=True)
    plaid_secret_encrypted = Column(String, nullable=True)
    plaid_env = Column(String, nullable=False, default="sandbox")
    # DEPRECATED (v0.10.2): Plaid keys are per-ledger now (models/plaid_credential.py); migrated, no longer read.
    # The ledger this user last switched to — the server-side fallback when a request names none.
    last_ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="SET NULL"), nullable=True)

    created_at = Column(DateTime, server_default=func.now())
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())

    __table_args__ = (
        # At most ONE instance admin. Partial unique index: only rows with
        # is_admin = 1 compete, so any number of non-admins is fine. Transferring
        # the role demotes the old admin before promoting the new one.
        Index("uq_single_admin", "is_admin", unique=True, sqlite_where=text("is_admin = 1")),
    )
