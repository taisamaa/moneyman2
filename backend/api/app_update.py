from fastapi import APIRouter, Depends, HTTPException
from fastapi.responses import FileResponse

from core.auth_deps import get_current_user
from models.user import UserModel
from services import app_update_service

router = APIRouter(prefix="/api/app-update", tags=["app-update"])


@router.get("")
def available(_user: UserModel = Depends(get_current_user)):
    """The app version this server carries, for the app to compare with its own. `available` is false on a server with none staged."""
    data = app_update_service.info()
    return {"available": data is not None, **(data or {})}


@router.get("/apk")
def download(_user: UserModel = Depends(get_current_user)):
    path = app_update_service.apk_path()
    if path is None:
        raise HTTPException(status_code=404, detail="This server has no app update to download.")
    return FileResponse(path, media_type="application/vnd.android.package-archive", filename="MoneyMan.apk")
