"""
FastAPI dependencies for authentication and database sessions.

Uses dependency injection instead of middleware for better type safety and testability.
"""
import secrets
from typing import Annotated
from fastapi import Depends, Header, HTTPException, Path, Request, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.database.connection import get_db
from app.config import settings
from app.core.limits import limit_airline
from app.database.tables import airlines
from app.services import airline_link, token_service
from sqlalchemy import select


class AirlineContext:
    """Authenticated airline context for request."""

    def __init__(
        self,
        airline_id: int,
        airline_identifier: str,
        airline_data: dict,
        token_id: int | None = None,
        token_issued: int | None = None,
    ):
        self.airline_id = airline_id
        self.airline_identifier = airline_identifier
        self.airline_data = airline_data  # JSON data from database
        self.token_id = token_id  # None when authenticated with a legacy Apple id
        self.token_issued = token_issued  # epoch seconds, None as token_id


async def get_airline_context(
    request: Request,
    airline_identifier: Annotated[str, Path(description="Airline identifier from URL")],
    authorization: Annotated[str | None, Header()] = None,
    db: Annotated[AsyncSession, Depends(get_db)] = None,
) -> AirlineContext:
    """
    Dependency that validates airline authentication.

    Extracts airline_identifier from path and validates Bearer token, which is either:
    - a token issued by a verified sign-in (POST airline/create with Apple, airline/flyfun), or
    - legacy: the airline's apple_identifier, only until settings.LEGACY_AUTH_UNTIL and
      only while the airline has never used verified sign-in.

    An airline linked to a FlyFun user also needs a recent ffb_ token and that user still
    approved and signed in (airline_link.check_linked_access).
    """
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid Bearer Token",
        )

    token = authorization.removeprefix("Bearer ")

    # Query airline from database
    query = select(airlines).where(
        airlines.c.airline_identifier == airline_identifier
    )
    result = await db.execute(query)
    row = result.fetchone()

    if not row:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Airline not found",
        )

    airline_dict = dict(row._mapping)
    airline_json = airline_dict.get("json_data", {})
    airline_id = airline_dict["airline_id"]
    found = None

    if token.startswith(token_service.TOKEN_PREFIX):
        found = await token_service.find_token(token, airline_id, db)
        if found is None:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid Bearer Token",
            )
    else:
        apple_identifier = airline_json.get("apple_identifier") or ""
        if not apple_identifier or not secrets.compare_digest(
            token.encode(), apple_identifier.encode()
        ):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid Bearer Token",
            )
        if not settings.legacy_auth_allowed or await token_service.has_verified_sign_in(
            airline_id, db
        ):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Please update the app and sign in again",
            )

    # An airline of a FlyFun user: token age, and the user still there and signed in
    await airline_link.check_linked_access(airline_id, found, db)
    limit_airline(request, airline_id)

    return AirlineContext(
        airline_id=airline_id,
        airline_identifier=airline_identifier,
        airline_data=airline_json,
        token_id=found[0] if found else None,
        token_issued=found[1] if found else None,
    )


async def get_system_auth(
    authorization: Annotated[str | None, Header()] = None,
) -> bool:
    """Dependency for system-level authentication (db setup, etc.)."""
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="System authentication required",
        )

    token = authorization.removeprefix("Bearer ")
    if not settings.SECRET or not secrets.compare_digest(token.encode(), settings.SECRET.encode()):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid system token",
        )

    return True


# Type aliases for cleaner router signatures
CurrentAirline = Annotated[AirlineContext, Depends(get_airline_context)]
SystemAuth = Annotated[bool, Depends(get_system_auth)]
DbSession = Annotated[AsyncSession, Depends(get_db)]

