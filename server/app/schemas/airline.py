"""
Airline API request/response schemas.
"""
from typing import Optional
from pydantic import Field
from app.models.base import BaseJsonModel
from app.services.signature_service import KEY_NAME_MAX_LENGTH, KEY_NAME_PATTERN


class AirlineCreate(BaseJsonModel):
    """Request schema for creating/updating an airline."""

    # Also names the airline's key files, hence the pattern
    apple_identifier: str = Field(
        ...,
        description="Apple identifier for authentication",
        pattern=KEY_NAME_PATTERN,
        max_length=KEY_NAME_MAX_LENGTH,
    )
    airline_name: Optional[str] = Field(None, description="Airline name")


class AirlineResponse(BaseJsonModel):
    """Response schema for airline data."""

    airline_id: int
    airline_identifier: str
    apple_identifier: str
    airline_name: Optional[str] = None

