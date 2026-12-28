"""
API schemas for Airport (used in Flight).
"""
from typing import Optional
from pydantic import BaseModel, Field

from app.core.limits import IDENTIFIER


class AirportSchema(BaseModel):
    """Schema for airport data in flight."""
    icao: str
    timezone_identifier: Optional[str] = Field(default="", alias="timezone_identifier")

    class Config:
        populate_by_name = True


class AirportInput(AirportSchema):
    """Airport in a request."""
    icao: str = Field(..., max_length=10)
    timezone_identifier: Optional[str] = Field(default="", max_length=IDENTIFIER)
