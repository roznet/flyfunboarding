"""
API schemas for Passenger endpoints.
"""
from typing import Optional
from pydantic import BaseModel, Field

from app.core.limits import NAME


class PassengerCreate(BaseModel):
    """Schema for creating/updating a passenger."""
    formatted_name: Optional[str] = Field(None, alias="formattedName", max_length=NAME)
    first_name: Optional[str] = Field(None, alias="firstName", max_length=NAME)
    middle_name: Optional[str] = Field(None, alias="middleName", max_length=NAME)
    last_name: Optional[str] = Field(None, alias="lastName", max_length=NAME)
    apple_identifier: str = Field(
        ...,
        alias="apple_identifier",
        description="Id of the contact on the phone, can be empty",
        max_length=NAME,
    )
    passenger_identifier: Optional[str] = Field(
        None, description="Set to edit that passenger", max_length=NAME
    )

    class Config:
        populate_by_name = True


class PassengerResponse(BaseModel):
    """Schema for passenger API responses."""
    formatted_name: Optional[str] = Field(None, alias="formattedName")
    first_name: Optional[str] = Field(None, alias="firstName")
    middle_name: Optional[str] = Field(None, alias="middleName")
    last_name: Optional[str] = Field(None, alias="lastName")
    apple_identifier: str
    passenger_id: Optional[int] = None
    passenger_identifier: Optional[str] = None
    stats: Optional[list] = None

    class Config:
        populate_by_name = True

