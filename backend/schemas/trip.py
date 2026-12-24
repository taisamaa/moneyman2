from datetime import date
from typing import List, Optional

from pydantic import BaseModel


class TripCreate(BaseModel):
    name: str
    location: Optional[str] = None
    start_date: date
    end_date: date
    account_ids: List[int]


class TripUpdate(BaseModel):
    name: Optional[str] = None
    location: Optional[str] = None
    start_date: Optional[date] = None
    end_date: Optional[date] = None
    account_ids: Optional[List[int]] = None
