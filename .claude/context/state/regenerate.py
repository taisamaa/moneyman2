#!/usr/bin/env python3
"""Rewrites the files in .claude/context/state/ from the code.

Why a script: these files used to be written by hand, field by field, and went stale within a release (they described a single-user
app long after ledgers shipped). The FACTS (routes, tables and columns, the migration chain, which module does what, which screens and
widgets exist) are now read from the code each time; the short hand-written NOTES (the "why" and the traps) live in NOTES below and are
the only part that needs a person.

Run it from the repo root after a change that adds or removes a route, table, service, screen or widget:

    docker run --rm -v "$PWD":/repo -w /repo/backend mm-test python /repo/.claude/context/state/regenerate.py

It needs the backend's Python packages only to read the table definitions (SQLAlchemy); everything else is plain text parsing. If the
packages are missing it still writes the other files and says the models file was skipped.
"""
from __future__ import annotations

import ast
import re
import sys
from datetime import date
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
OUT = Path(__file__).resolve().parent
TODAY = date.today().isoformat()

# --------------------------------------------------------------------------------------------------------------------------------
# Hand-written notes: the parts a script cannot know. Keep each short and true; delete a line the day it stops being true.
# --------------------------------------------------------------------------------------------------------------------------------
NOTES = {
    "state-overview.md": """\
# Project state overview

Last regenerated: {today} (by `regenerate.py` in this folder). Read this first, then the layer file for the area you are changing. The
append-only logs one level up say *why* (`decisions.md`, `rejections.md`, `invariants.md`, `feature-log.md`); this folder says *what is
there now*. Feature requirements and their tests are in `features/*.md` at the repo root.

## Tech stack
- **Backend**: FastAPI + SQLAlchemy + SQLite (`DATABASE_URL`), schema owned by Alembic (no `create_all`, no ad-hoc ALTER). The Docker image has
  no compiler (570 MB). Python 3.11.
- **Frontend**: Flutter, one dark theme (`core/theme.dart`), a Dio `ApiService` as the only HTTP boundary. The backend also serves the
  Flutter web build at `/`.
- **CI/release**: self-hosted Jenkins (`Jenkinsfile`). A tag build runs pytest, `flutter analyze`, a Docker build, then publishes the prod APK
  and pushes `ghcr.io/taisamaa/moneyman-backend:<tag>` and `:latest`. Gitflow-lite: `feature/*` -> `dev` -> `main` (tags only).
- **Versions**: product version lives in three places a test keeps equal (`frontend/lib/core/app_version.dart`, `pubspec.yaml`,
  `APP_VERSION` in `backend/main.py`). `API_VERSION` (4.0.0) moves only on a breaking contract change.

## Who owns data: ledgers
A **ledger** owns everything financial; a person sees it as a member. Services take `core.scope.Scope(user_id, ledger_id)` and filter by
`ledger_id`, never by `user_id` (invariants 10-12; `docs/LEDGERS.md`). Layouts and Home-planner scenarios are the exception: private to one
member of one ledger (invariant 14). Plaid keys are per ledger (`plaid_credentials`, assigned by the admin). Every new id-addressed route
must be added to `backend/tests/test_ledger_isolation_matrix.py`.

## Auth
Multi-user, short-lived JWT access tokens + rotated, hashed refresh tokens, argon2, optional TOTP MFA. Registration is admin-gated (create a
user, or a 72-hour invite link). The PIN/biometric app lock is local UI only and does not protect the API.

## Features shipped or in progress (details in `features/` and `docs/releases/`)
- Accounts, net worth, balance history; manual and Plaid-synced accounts; liabilities.
- **Buckets are goals** (v0.11.0): target, date, pace, history, complete/archive; several **income sources** per goal, routed when a deposit
  is recorded; **Routing** tab (splits, Fixes with Undo, Flow). `backend-services.md` -> `goal_service`, `routing_service`, `income_source_service`.
- **Dashboard** with a per-member customizable Overview (v0.11.0); Budget group in the menu; **Home planner** (maths in the app, weekly rate from FRED).
- Expenses and income: manual, CSV/OFX/PDF import, categorization, rename rules, Uncategorized, HYSA/credits kinds, recurring, trips, budgets and snapshot.
- Investments: lots, ST/LT gains, pricing, Fidelity import, Plaid holdings.
- **Bank connection health** (v0.11.1, unreleased): classification, backoff, self-healing probes, repair in place, re-link adoption.
- **Market comparison** (v0.11.1, unreleased): S&P 500 / Dow / Nasdaq Composite from FRED against a deposit-adjusted portfolio return.
- Multi-user, MFA, admin (backups, logs, health, restart), instance settings.

## Traps worth knowing before touching related code
- **Sign conventions differ by source**: the app uses negative = outflow; Plaid's `amount > 0` means money left (flipped in `plaid_sync_service`);
  card statement PDFs print charges positive (flipped in the parsers). Crossing these is a repeat bug class.
- **"Today" is the server's local date** (`date.today()`) everywhere a `Date` is compared; stored *timestamps* are naive UTC. SQLite's
  `date('now')` is UTC, so never use it for a `Date` column (the v0.11.0 migration did and failed on Jenkins; see `rejections.md` 2026-10-06).
- **Two importers**: `services/import_service.py` (legacy, balance only) vs `expense_import_service.py` (current, real transactions).
- **`billpay` kind is saved but hidden** (card payments); not the same as `ignore_rules`.
- **A Plaid failure is never shown raw** and a bank waiting on the member is probed, not synced (invariant 16).
- **A portfolio is compared with an index only on a deposit-adjusted return** (invariant 17).
- **Flutter tests**: load the real Roboto font (`test/helpers/fonts.dart`; the default test font is ~40% wider), pass `ApiService` into screens,
  use `FakeApi` (`throwing[...]` for a specific error), and test a layout at 360 px. API errors go through `core/error_text.dart`, never `$e`.
- **Dev machine**: a backend container named `moneyman_backend_dev` on this laptop is an old (API 3.0.0) image, not the user's real server.
""",
    "backend-api.md": """\
# Backend: routes

Last regenerated: {today}. Thin handlers: marshal request and response and call a service (invariant 3). Every protected route depends on
`get_scope` (a `Scope(user_id, ledger_id)`) or `get_current_user` / `get_current_admin_user`. Paths and handlers below are read from the code.
Request and response shapes: `docs/API.md`.
""",
    "backend-models.md": """\
# Backend: tables and migrations

Last regenerated: {today}. Tables and columns are read from the SQLAlchemy models; the chain from the Alembic files. Notes:
- Ledger-owned tables carry `ledger_id` (CASCADE) and keep `user_id` as the creator. Filter by `ledger_id`.
- `accounts.plaid_item_id` is SET NULL on purpose: disconnecting a bank keeps its history.
- `plaid_items.status` (`active`/`error`/`disconnected`) is the old coarse flag; `health` is the real state (v0.11.1).
- A bucket's `started_on` and goal columns, `income_sources`, `account_deposits`, `bucket_history`, `dashboard_layouts`, `home_scenarios` came with v0.11.0.
- Every migration must be additive and reversible where it can be; a test seeds the previous head and checks the upgrade and downgrade.
""",
    "backend-services.md": """\
# Backend: services

Last regenerated: {today}. Business logic lives here (invariant 3); services take a `Scope` and never import FastAPI request objects (they may
raise `HTTPException`). Each entry is the module's own docstring plus its public functions.
""",
    "backend-core.md": """\
# Backend: core

Last regenerated: {today}. Cross-cutting pieces: database session, config, auth dependencies, the `Scope`, crypto, categorization, pricing,
and the Plaid client and error table.
""",
    "frontend-screens.md": """\
# Frontend: screens

Last regenerated: {today}. A screen takes an optional `ApiService? api` so a test can pass a `FakeApi`; screens call HTTP only through `ApiService`
(invariant 4). Each entry is the file's first doc comment.
""",
    "frontend-widgets.md": """\
# Frontend: widgets

Last regenerated: {today}. Presentational widgets take plain maps (the API's JSON) so they are testable without a server. Sub-folders group a
feature: `bank/`, `goal/`, `home/`, `investments/`, `overview/`, `routing/`.
""",
    "frontend-services.md": """\
# Frontend: services and core logic

Last regenerated: {today}. `lib/services/` is the app's contact with the outside (HTTP, storage, lock, backend choice). `lib/core/` is pure
Dart logic with its own tests: money and date formatting, the mortgage maths, dashboard layout registry, routing rules, bank health wording,
benchmark rebasing, error text. Prefer adding logic to `core/` over a screen.
""",
}


def doc_first_lines(text: str, n: int = 2) -> str:
    lines = [l.strip() for l in text.strip().splitlines() if l.strip()]
    return " ".join(lines[:n])[:260]


# ---------------------------------------------------------------- backend api ---------------------------------------------------
_ROUTE = re.compile(r'@(?:router|app)\.(get|post|put|patch|delete)\(\s*"([^"]*)"')
_PREFIX = re.compile(r'APIRouter\([^)]*prefix="([^"]*)"')


def routes_section() -> str:
    out = []
    files = sorted((REPO / "backend/api").glob("*.py")) + sorted((REPO / "backend/routers").glob("*.py")) + [REPO / "backend/main.py"]
    for f in files:
        if f.name == "__init__.py":
            continue
        src = f.read_text()
        prefix_m = _PREFIX.search(src)
        prefix = prefix_m.group(1) if prefix_m else ""
        rows = []
        lines = src.splitlines()
        for i, line in enumerate(lines):
            m = _ROUTE.search(line)
            if not m:
                continue
            handler = ""
            for nxt in lines[i + 1:i + 8]:
                d = re.match(r"\s*(?:async\s+)?def\s+(\w+)", nxt)
                if d:
                    handler = d.group(1)
                    break
            path = (prefix if f.name != "main.py" else "") + m.group(2)
            rows.append((m.group(1).upper(), path or "/", handler))
        if rows:
            out.append(f"## `{f.relative_to(REPO)}`" + (f" (prefix `{prefix}`)" if prefix else ""))
            out.append("")
            out.extend(f"- `{m} {p}` -> `{h}`" for m, p, h in rows)
            out.append("")
    return "\n".join(out)


# ---------------------------------------------------------------- backend models ------------------------------------------------
def models_section() -> str:
    try:
        sys.path.insert(0, str(REPO / "backend"))
        import models  # noqa: F401
        from core.database import Base
    except Exception as exc:  # the packages are not installed here
        return f"_Table list skipped: could not import the models ({exc.__class__.__name__}). Run this script in the backend image._\n"
    out = []
    for name, table in sorted(Base.metadata.tables.items()):
        out.append(f"## `{name}`")
        out.append("")
        for col in table.columns:
            bits = [str(col.type)]
            if col.primary_key:
                bits.append("PK")
            if not col.nullable and not col.primary_key:
                bits.append("not null")
            if col.unique:
                bits.append("unique")
            for fk in col.foreign_keys:
                ondelete = f" {fk.ondelete}" if fk.ondelete else ""
                bits.append(f"-> {fk.column.table.name}.{fk.column.name}{ondelete}")
            out.append(f"- `{col.name}`: {', '.join(bits)}")
        for c in table.constraints:
            if c.__class__.__name__ == "UniqueConstraint" and len(c.columns) > 1:
                out.append(f"- unique together: {', '.join(c.columns.keys())}")
        out.append("")
    return "\n".join(out)


def migrations_section() -> str:
    rows = []
    for f in sorted((REPO / "backend/alembic/versions").glob("*.py")):
        tree = ast.parse(f.read_text())
        vals = {}
        for n in tree.body:
            if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Name):
                vals[n.targets[0].id] = n.value
            elif isinstance(n, ast.AnnAssign) and isinstance(n.target, ast.Name) and n.value is not None:
                vals[n.target.id] = n.value
        rev = vals.get("revision")
        down = vals.get("down_revision")
        if rev is None:
            continue
        d = down.value if isinstance(down, ast.Constant) and down.value else "(base)"
        rows.append((rev.value, d, doc_first_lines(ast.get_docstring(tree) or "", 1)))
    by_down = {d: (r, t) for r, d, t in rows}
    chain, cur, seen = [], "(base)", set()
    while cur in by_down and cur not in seen:
        seen.add(cur)
        r, t = by_down[cur]
        chain.append((r, t))
        cur = r
    head = chain[-1][0] if chain else "?"
    lines = [f"## Migration chain ({len(chain)} revisions, head `{head}`)", ""]
    lines.extend(f"{i + 1}. `{r}`: {t}" for i, (r, t) in enumerate(chain))
    return "\n".join(lines) + "\n"


# ---------------------------------------------------------------- python modules -----------------------------------------------
def py_modules_section(folder: str) -> str:
    out = []
    for f in sorted((REPO / folder).glob("*.py")):
        if f.name == "__init__.py":
            continue
        try:
            tree = ast.parse(f.read_text())
        except SyntaxError:
            continue
        doc = ast.get_docstring(tree) or ""
        funcs = [n.name for n in tree.body if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)) and not n.name.startswith("_")]
        classes = [n.name for n in tree.body if isinstance(n, ast.ClassDef)]
        lines = len(f.read_text().splitlines())
        out.append(f"## `{f.name}` ({lines} lines)")
        out.append("")
        out.append(doc_first_lines(doc) or "_No module docstring._")
        if classes:
            out.append("")
            out.append("Classes: " + ", ".join(f"`{c}`" for c in classes[:10]))
        if funcs:
            out.append("")
            more = f" (+{len(funcs) - 14} more)" if len(funcs) > 14 else ""
            out.append("Public: " + ", ".join(f"`{n}`" for n in funcs[:14]) + more)
        out.append("")
    return "\n".join(out)


# ---------------------------------------------------------------- dart files ----------------------------------------------------
def dart_section(folder: str, recurse: bool = True) -> str:
    base = REPO / folder
    files = sorted(base.rglob("*.dart") if recurse else base.glob("*.dart"))
    out = []
    for f in files:
        text = f.read_text()
        docs = []
        for line in text.splitlines():
            s = line.strip()
            if s.startswith("///"):
                docs.append(s[3:].strip())
            elif docs:
                break
            elif s.startswith("//") or s.startswith("import") or s.startswith("export") or s.startswith("part") or not s:
                continue
        classes = re.findall(r"^(?:abstract\s+)?(?:class|enum|mixin)\s+(\w+)", text, re.M)
        public = [c for c in classes if not c.startswith("_")]
        rel = f.relative_to(base)
        out.append(f"- `{rel}` ({len(text.splitlines())} lines): " + (" ".join(d for d in docs if d)[:240] if docs else "_no doc comment_")
                   + (f" Types: {', '.join(f'`{c}`' for c in public[:6])}" if public else ""))
    return "\n".join(out) + "\n"


def write(name: str, body: str) -> None:
    (OUT / name).write_text(NOTES[name].format(today=TODAY) + "\n" + body.rstrip() + "\n")
    print(f"wrote {name}")


def main() -> None:
    write("state-overview.md", "")
    write("backend-api.md", routes_section())
    write("backend-models.md", models_section() + "\n" + migrations_section())
    write("backend-services.md", py_modules_section("backend/services"))
    write("backend-core.md", py_modules_section("backend/core"))
    write("frontend-screens.md", dart_section("frontend/lib/screens", recurse=False))
    write("frontend-widgets.md", dart_section("frontend/lib/widgets"))
    write("frontend-services.md", "## `lib/services/`\n\n" + dart_section("frontend/lib/services", recurse=False) + "\n## `lib/core/`\n\n" + dart_section("frontend/lib/core", recurse=False))


if __name__ == "__main__":
    main()
