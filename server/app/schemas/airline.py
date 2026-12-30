"""
Airline API request/response schemas.
"""
from typing import Optional
from pydantic import Field, model_validator
from app.core.limits import TEXT
from app.models.base import BaseJsonModel
from app.services.signature_service import KEY_NAME_MAX_LENGTH, KEY_NAME_PATTERN, KEY_NAME_PREFIX


class AirlineCreate(BaseJsonModel):
    """
    Request schema for signing in: creates the airline the first time.

    With identity_token + nonce the Apple id comes from the verified token and
    apple_identifier is ignored. Without them (older app versions) it is trusted as sent.
    """

    identity_token: Optional[str] = Field(
        None, description="Identity token from Sign in with Apple", max_length=8192
    )
    nonce: Optional[str] = Field(
        None,
        description="Raw nonce; its SHA-256 (hex) was the Apple request's nonce",
        min_length=16,
        max_length=256,
    )

    # Also names the airline's key files, hence the pattern
    apple_identifier: Optional[str] = Field(
        None,
        description="Apple identifier, legacy sign-in only",
        pattern=KEY_NAME_PATTERN,
        max_length=KEY_NAME_MAX_LENGTH,
    )
    airline_name: Optional[str] = Field(None, description="Airline name", max_length=TEXT)

    @model_validator(mode="after")
    def _check_credentials(self):
        if self.identity_token is not None:
            if self.nonce is None:
                raise ValueError("nonce is required with identity_token")
        elif self.apple_identifier is None:
            raise ValueError("identity_token or apple_identifier is required")
        elif self.apple_identifier.startswith(KEY_NAME_PREFIX):
            raise ValueError("invalid apple_identifier")  # the key names of FlyFun airlines
        return self


class AirlineUpdate(BaseJsonModel):
    """Request schema for renaming an airline."""

    airline_name: str = Field(..., description="Airline name", max_length=TEXT)


class AirlineResponse(BaseJsonModel):
    """Response schema for airline data."""

    airline_id: int
    airline_identifier: str
    apple_identifier: str = ""  # "" for an airline made by FlyFun sign-in
    airline_name: Optional[str] = None


class AirlineCreateResponse(AirlineResponse):
    """Response of airline/create: the only time a token is shown."""

    token: Optional[str] = None


class FlyFunSignIn(BaseJsonModel):
    """
    Request schema of airline/flyfun: a FlyFun app ticket, only ever taken from this body
    (never a URL: a ticket isn't tied to a device, an injected one would sign the victim in
    as someone else).
    """

    ticket: str = Field(..., description="FlyFun app ticket for boarding", max_length=2048)
    airline_name: Optional[str] = Field(None, description="Airline name", max_length=TEXT)


class FlyFunLink(BaseJsonModel):
    """Request schema of airline/{id}/link."""

    ticket: str = Field(..., description="FlyFun app ticket for boarding", max_length=2048)


class AppleProof(BaseJsonModel):
    """Request schema of airline/unlink: a new Sign in with Apple, as in airline/create."""

    identity_token: str = Field(..., description="Identity token", max_length=8192)
    nonce: str = Field(..., description="Raw nonce", min_length=16, max_length=256)
