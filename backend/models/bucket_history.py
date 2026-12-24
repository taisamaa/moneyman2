from sqlalchemy import Column, DateTime, Float, ForeignKey, Integer, String
from sqlalchemy.sql import func

from core.database import Base


class BucketHistoryModel(Base):
    """Every change to a bucket's balance, oldest first (v0.11.0): the contribution history and the balance-over-time chart.

    kind: "opening" (balance the bucket had when history began) | "seed" (starting earmark at creation) | "deposit" (routed
    from a deposit) | "payment" (money taken out) | "manual" (balance edited by hand) | "trip" (trip spend netted out of a linked
    bucket, or given back). `amount` is signed; `balance_after` is the balance once this row applied, so a chart never has to
    replay the rows. "opening" and "seed" are not savings and are left out of the monthly-saving average.
    """

    __tablename__ = "bucket_history"

    id = Column(Integer, primary_key=True, index=True)
    bucket_id = Column(Integer, ForeignKey("buckets.id", ondelete="CASCADE"), nullable=False, index=True)
    kind = Column(String, nullable=False)
    amount = Column(Float, nullable=False)
    balance_after = Column(Float, nullable=False)
    note = Column(String, nullable=True)  # e.g. the income source or account it came from
    created_at = Column(DateTime, server_default=func.now(), index=True)
