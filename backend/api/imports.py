from fastapi import APIRouter, Depends, File, Form, HTTPException, UploadFile, status
from fastapi.concurrency import run_in_threadpool
from sqlalchemy.orm import Session

from core import config
from core.scope import Scope
from core.auth_deps import get_scope
from core.database import get_db
from schemas.import_schema import ImportSummary
from services import import_service

router = APIRouter(prefix="/api/import", tags=["import"])


async def read_capped(file: UploadFile) -> bytes:
    """The uploaded file's bytes, refusing anything over MAX_UPLOAD_MB (413) without reading the rest into memory."""
    limit = config.MAX_UPLOAD_MB * 1024 * 1024
    chunks, total = [], 0
    while True:
        chunk = await file.read(1024 * 1024)
        if not chunk:
            break
        total += len(chunk)
        if total > limit:
            raise HTTPException(
                status.HTTP_413_REQUEST_ENTITY_TOO_LARGE, f"That file is too large (the limit is {config.MAX_UPLOAD_MB} MB)."
            )
        chunks.append(chunk)
    return b"".join(chunks)


@router.post("/statement", response_model=ImportSummary)
async def import_statement(
    account_id: int = Form(...),
    apply: bool = Form(True),
    file: UploadFile = File(...),
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Import an OFX/QFX or CSV statement and update the account balance.

    Set ``apply=false`` to preview what would change without writing anything —
    the response reports the parsed balance and transactions either way.
    """
    content = await read_capped(file)
    # Parsing is synchronous/CPU-bound; offload to the threadpool so it doesn't
    # block the event loop for other concurrent requests.
    return await run_in_threadpool(
        import_service.import_statement,
        db,
        account_id=account_id,
        filename=file.filename,
        content_bytes=content,
        apply=apply,
        scope=scope,
    )
