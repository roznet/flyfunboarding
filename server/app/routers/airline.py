"""
Airline management endpoints.

Matches PHP AirlineController functionality.
"""
from fastapi import APIRouter, HTTPException, status
from fastapi.concurrency import run_in_threadpool
from sqlalchemy import delete, select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.dialects.mysql import insert as mysql_insert
import hashlib

from app.config import settings
from app.dependencies import CurrentAirline, DbSession
from app.database.tables import airlines
from app.schemas.airline import (
    AirlineCreate,
    AirlineCreateResponse,
    AirlineResponse,
    AirlineUpdate,
)
from app.models.airline import Airline
from app.services import token_service
from app.services.apple_identity import (
    AppleUnavailable,
    InvalidIdentityToken,
    verify_identity_token,
)
from app.services.signature_service import SignatureService

router = APIRouter()

# Name of a new airline when the app doesn't send one, same as the app's own default
DEFAULT_AIRLINE_NAME = "My Airline"


def airline_identifier_from_apple_identifier(apple_identifier: str) -> str:
    """
    Generate airline identifier from Apple identifier.

    Matches PHP: hash('sha1', $identifier)
    """
    return hashlib.sha1(apple_identifier.encode()).hexdigest()


@router.post("/create", response_model=AirlineCreateResponse, status_code=status.HTTP_200_OK)
async def create_airline(
    airline_data: AirlineCreate,
    db: DbSession,
):
    """
    Sign in: create the airline of an Apple user, or update its name.

    - With identity_token + nonce: the Apple user is verified and the response has a
      `token` to use as Bearer from then on. The airline's Apple id stops working as one.
    - Without (app versions before verified sign-in): apple_identifier is trusted as sent,
      as in PHP. Refused after settings.LEGACY_AUTH_UNTIL or once the airline has upgraded.
    """
    verified = airline_data.identity_token is not None
    if verified:
        try:
            apple_identifier = await run_in_threadpool(
                verify_identity_token, airline_data.identity_token, airline_data.nonce
            )
        except InvalidIdentityToken:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid identity token",
            )
        except AppleUnavailable:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Sign in with Apple is temporarily unavailable",
            )
    else:
        apple_identifier = airline_data.apple_identifier

    airline_identifier = airline_identifier_from_apple_identifier(apple_identifier)

    if not verified:
        allowed = settings.legacy_auth_allowed
        if allowed:
            result = await db.execute(
                select(airlines.c.airline_id).where(
                    airlines.c.airline_identifier == airline_identifier
                )
            )
            existing_id = result.scalar_one_or_none()
            allowed = existing_id is None or not await token_service.has_verified_sign_in(
                existing_id, db
            )
        if not allowed:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Please update the app to sign in",
            )

    # Prepare JSON data for storage
    json_data = {
        "apple_identifier": apple_identifier,
        "airline_name": airline_data.airline_name,
    }
    if verified and airline_data.airline_name is None:
        json_data["airline_name"] = DEFAULT_AIRLINE_NAME  # only used if the airline is new

    # MySQL INSERT ... ON DUPLICATE KEY UPDATE
    stmt = mysql_insert(airlines).values(
        airline_identifier=airline_identifier,
        json_data=json_data,
    )
    if verified and airline_data.airline_name is None:
        # Signing in again without a name keeps the current one (no-op update)
        stmt = stmt.on_duplicate_key_update(airline_identifier=airline_identifier)
    else:
        stmt = stmt.on_duplicate_key_update(json_data=json_data)

    await db.execute(stmt)

    # Retrieve the created/updated airline
    query = select(airlines).where(
        airlines.c.airline_identifier == airline_identifier
    )
    result = await db.execute(query)
    row = result.fetchone()

    if not row:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid Airline",
        )

    # Convert to model
    airline_dict = dict(row._mapping)
    airline_json = airline_dict.get("json_data", {})
    airline_json["airline_id"] = airline_dict["airline_id"]
    airline_json["airline_identifier"] = airline_dict["airline_identifier"]

    airline = Airline.model_validate(airline_json)
    response = airline.to_json()
    if verified:
        response["token"] = await token_service.issue_token(airline_dict["airline_id"], db)
    await db.commit()  # airline and token together
    return response


@router.get("/{airline_identifier}", response_model=AirlineResponse)
async def get_airline(
    airline: CurrentAirline,
    db: DbSession,
):
    """
    Get airline by identifier.

    Matches PHP: GET /v1/airline/{airline_identifier}
    Authentication handled by CurrentAirline dependency.
    """
    # Airline is already validated and loaded by dependency
    airline_model = Airline.model_validate(
        {
            **airline.airline_data,
            "airline_id": airline.airline_id,
            "airline_identifier": airline.airline_identifier,
        }
    )
    return airline_model.to_json()


@router.post("/{airline_identifier}", response_model=AirlineResponse)
async def update_airline(
    update_data: AirlineUpdate,
    airline: CurrentAirline,
    db: DbSession,
):
    """Rename the airline (older app versions do it through airline/create)."""
    json_data = {**airline.airline_data, "airline_name": update_data.airline_name}
    await db.execute(
        update(airlines).where(airlines.c.airline_id == airline.airline_id).values(json_data=json_data)
    )
    await db.commit()
    return Airline.model_validate(
        {
            **json_data,
            "airline_id": airline.airline_id,
            "airline_identifier": airline.airline_identifier,
        }
    ).to_json()


@router.delete("/{airline_identifier}/token", status_code=status.HTTP_200_OK)
async def sign_out(
    airline: CurrentAirline,
    db: DbSession,
):
    """Sign out: revoke the token used for this request, other devices keep theirs."""
    if airline.token_id is not None:
        await token_service.revoke_token(airline.token_id, db)
    return {"status": 1}


@router.get("/{airline_identifier}/keys")
async def get_airline_keys(
    airline: CurrentAirline,
    db: DbSession,
):
    """
    Get airline's public keys.

    Matches PHP: GET /v1/airline/{airline_identifier}/keys
    Returns array of public key objects.
    """
    # Get apple_identifier from airline data
    apple_identifier = airline.airline_data.get("apple_identifier")
    if not apple_identifier:
        return []
    
    # Retrieve or create signature service for this airline
    try:
        signer = SignatureService.retrieve_or_create(apple_identifier)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid Airline",
        )
    
    # Export public keys (returns dict with 'baseName' and 'publicKey')
    public_keys = signer.export_public_keys()
    
    # Return as array (matching PHP structure)
    return [public_keys]


@router.delete("/{airline_identifier}", status_code=status.HTTP_200_OK)
async def delete_airline(
    airline: CurrentAirline,
    db: DbSession,
):
    """
    Delete airline, with its data and tokens (database cascade) and its key files.

    Matches PHP: DELETE /v1/airline/{airline_identifier}
    """
    stmt = delete(airlines).where(airlines.c.airline_id == airline.airline_id)
    await db.execute(stmt)
    await db.commit()
    SignatureService.delete_keys(airline.airline_data.get("apple_identifier") or "")

    return {
        "status": 1,
        "airline_identifier": airline.airline_identifier,
    }

