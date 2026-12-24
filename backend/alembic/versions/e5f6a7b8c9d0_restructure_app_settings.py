"""restructure app_settings to a per-user (user_id, key) primary key

Revision ID: e5f6a7b8c9d0
Revises: d4e5f6a7b8c9
Create Date: 2026-08-07 00:20:00.000000

"""
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


revision: str = 'e5f6a7b8c9d0'
down_revision: Union[str, Sequence[str], None] = 'd4e5f6a7b8c9'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    conn = op.get_bind()
    admin_id = conn.exec_driver_sql("SELECT id FROM users ORDER BY id LIMIT 1").scalar()

    # SQLite can't ALTER a primary key in place — full table rebuild.
    op.create_table(
        'app_settings_new',
        sa.Column('user_id', sa.Integer(), nullable=False),
        sa.Column('key', sa.String(), nullable=False),
        sa.Column('value', sa.String(), nullable=True),
        sa.ForeignKeyConstraint(['user_id'], ['users.id'], ondelete='CASCADE'),
        sa.PrimaryKeyConstraint('user_id', 'key'),
    )
    if admin_id is not None:
        conn.exec_driver_sql(
            "INSERT INTO app_settings_new (user_id, key, value) "
            "SELECT ?, key, value FROM app_settings",
            (admin_id,),
        )
    op.drop_table('app_settings')
    op.rename_table('app_settings_new', 'app_settings')


def downgrade() -> None:
    conn = op.get_bind()
    op.create_table(
        'app_settings_old',
        sa.Column('key', sa.String(), nullable=False),
        sa.Column('value', sa.String(), nullable=True),
        sa.PrimaryKeyConstraint('key'),
    )
    conn.exec_driver_sql(
        "INSERT INTO app_settings_old (key, value) "
        "SELECT key, value FROM app_settings GROUP BY key"
    )
    op.drop_table('app_settings')
    op.rename_table('app_settings_old', 'app_settings')
