"""
API schemas for Aircraft endpoints.
"""
from typing import Optional
from pydantic import BaseModel, Field

from app.core.limits import IDENTIFIER, SHORT_TEXT, TEXT


class AircraftCreate(BaseModel):
    """Schema for creating/updating an aircraft."""
    registration: str = Field(..., description="Aircraft registration", max_length=SHORT_TEXT)
    type: str = Field(..., description="Aircraft type", max_length=TEXT)
    aircraft_identifier: Optional[str] = Field(
        None, description="Set to edit that aircraft", max_length=IDENTIFIER
    )


class AircraftResponse(BaseModel):
    """Schema for aircraft API responses."""
    registration: str
    type: str
    aircraft_id: Optional[int] = None
    aircraft_identifier: Optional[str] = None
    stats: Optional[list] = None

