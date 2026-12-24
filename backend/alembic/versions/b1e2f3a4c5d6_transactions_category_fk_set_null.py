"""transactions.category_id FK ondelete SET NULL

Revision ID: b1e2f3a4c5d6
Revises: 9ed6dc534fc5
Create Date: 2026-08-06 00:00:00.000000

"""
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = 'b1e2f3a4c5d6'
down_revision: Union[str, Sequence[str], None] = '9ed6dc534fc5'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

# The original FK was created unnamed (SQLite auto-generated name), so we
# assign it a stable name via naming_convention to target it for drop/recreate
# in batch mode.
NAMING_CONVENTION = {
    "fk": "fk_%(table_name)s_%(column_0_name)s_%(referred_table_name)s"
}
FK_NAME = "fk_transactions_category_id_categories"


def upgrade() -> None:
    """Upgrade schema."""
    with op.batch_alter_table(
        "transactions", schema=None, naming_convention=NAMING_CONVENTION
    ) as batch_op:
        batch_op.drop_constraint(FK_NAME, type_="foreignkey")
        batch_op.create_foreign_key(
            FK_NAME,
            "categories",
            ["category_id"],
            ["id"],
            ondelete="SET NULL",
        )


def downgrade() -> None:
    """Downgrade schema."""
    with op.batch_alter_table(
        "transactions", schema=None, naming_convention=NAMING_CONVENTION
    ) as batch_op:
        batch_op.drop_constraint(FK_NAME, type_="foreignkey")
        batch_op.create_foreign_key(
            FK_NAME,
            "categories",
            ["category_id"],
            ["id"],
        )
