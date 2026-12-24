"""ledger -> bucket link for trip spend (v0.10.1)

`ledgers.trip_bucket_id` names the bucket (e.g. "Travel") trip spend is
deducted from; `trip_bucket_deductions` records what has been deducted per
trip transaction so edits/deletes/un-tags refund exactly. Additive only —
nothing is linked or deducted until the user links a bucket.

Revision ID: b4c5d6e7f8a9
Revises: a3b4c5d6e7f8
Create Date: 2026-09-29 00:00:00.000000

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = 'b4c5d6e7f8a9'
down_revision: Union[str, Sequence[str], None] = 'a3b4c5d6e7f8'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    with op.batch_alter_table('ledgers', schema=None) as batch_op:
        batch_op.add_column(sa.Column('trip_bucket_id', sa.Integer(), nullable=True))
        batch_op.create_foreign_key(
            'fk_ledgers_trip_bucket', 'buckets', ['trip_bucket_id'], ['id'], ondelete='SET NULL'
        )
    op.create_table(
        'trip_bucket_deductions',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('ledger_id', sa.Integer(), nullable=False),
        sa.Column('transaction_id', sa.Integer(), nullable=False),
        sa.Column('bucket_id', sa.Integer(), nullable=False),
        sa.Column('amount', sa.Float(), nullable=False),
        sa.ForeignKeyConstraint(['ledger_id'], ['ledgers.id'], ondelete='CASCADE'),
        sa.UniqueConstraint('transaction_id', name='uq_trip_bucket_deduction_txn'),
    )
    op.create_index('ix_trip_bucket_deductions_ledger_id', 'trip_bucket_deductions', ['ledger_id'])
    op.create_index('ix_trip_bucket_deductions_transaction_id', 'trip_bucket_deductions', ['transaction_id'])


def downgrade() -> None:
    # Refund every recorded deduction first so downgrading doesn't leave the
    # bucket permanently short of money the (now-gone) link had taken.
    conn = op.get_bind()
    conn.execute(sa.text("""
        UPDATE buckets SET balance = balance + COALESCE(
            (SELECT SUM(d.amount) FROM trip_bucket_deductions d WHERE d.bucket_id = buckets.id), 0)
        WHERE id IN (SELECT bucket_id FROM trip_bucket_deductions)
    """))
    op.drop_table('trip_bucket_deductions')
    with op.batch_alter_table('ledgers', schema=None) as batch_op:
        batch_op.drop_constraint('fk_ledgers_trip_bucket', type_='foreignkey')
        batch_op.drop_column('trip_bucket_id')
