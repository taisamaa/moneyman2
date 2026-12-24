from sqlalchemy import create_engine, event
from sqlalchemy.orm import declarative_base, sessionmaker

from core.config import DATABASE_URL

# -------------------------------------------------------------------------
# DATABASE ENGINE & SESSION SETUP
# -------------------------------------------------------------------------
# timeout=30: SQLite allows one writer at a time, and the Plaid background
# sync writes on its own thread while requests write on theirs. Without a
# busy timeout the loser gets an immediate "database is locked" error (a 500
# for the user, or a failed sync); with it, it just waits its turn.
engine = create_engine(DATABASE_URL, connect_args={"check_same_thread": False, "timeout": 30})
SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)
Base = declarative_base()


@event.listens_for(engine, "connect")
def set_sqlite_pragma(dbapi_connection, connection_record):
    """Enforce Foreign Key constraints in SQLite (off by default)."""
    cursor = dbapi_connection.cursor()
    cursor.execute("PRAGMA foreign_keys=ON")
    cursor.close()


def get_db():
    """FastAPI dependency that yields a request-scoped DB session."""
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
