"""
Airline management endpoints.

Matches PHP AirlineController functionality.
"""
import time

from fastapi import APIRouter, HTTPException, Request, status
from fastapi.concurrency import run_in_threadpool
from sqlalchemy import delete, select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.dialects.mysql import insert as mysql_insert

from app.config import settings
from app.core.limits import check_new_airline, client_key
from app.dependencies import CurrentAirline, DbSession
from app.database.tables import airlines
from app.schemas.airline import (
    AppleProof,
    AirlineCreate,
    AirlineCreateResponse,
    AirlineResponse,
    AirlineUpdate,
    FlyFunLink,
    FlyFunSignIn,
)
from app.models.airline import Airline
from app.services import airline_link, flyfun_ticket, token_service
from app.services.apple_identity import (
    AppleUnavailable,
    InvalidIdentityToken,
    verify_identity_token,
)
from app.services.flyfun_users import FlyFunUsersUnavailable
from app.services.signature_service import SignatureService, airline_key_name

router = APIRouter()

# Name of a new airline when the app doesn't send one, same as the app's own default
DEFAULT_AIRLINE_NAME = airline_link.DEFAULT_AIRLINE_NAME
airline_identifier_from_apple_identifier = airline_link.apple_airline_identifier


async def _apple_user(identity_token: str, nonce: str) -> str:
    """The Apple id of a verified Sign in with Apple."""
    try:
        return await run_in_threadpool(verify_identity_token, identity_token, nonce)
    except InvalidIdentityToken:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid identity token",
        ) from None
    except AppleUnavailable:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Sign in with Apple is temporarily unavailable",
        ) from None


@router.post("/create", response_model=AirlineCreateResponse, status_code=status.HTTP_200_OK)
async def create_airline(
    airline_data: AirlineCreate,
    request: Request,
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
        apple_identifier = await _apple_user(airline_data.identity_token, airline_data.nonce)
    else:
        apple_identifier = airline_data.apple_identifier

    airline_identifier = airline_identifier_from_apple_identifier(apple_identifier)

    existing_id = await db.scalar(
        select(airlines.c.airline_id).where(airlines.c.airline_identifier == airline_identifier)
    )

    if not verified:
        allowed = settings.legacy_auth_allowed and (
            existing_id is None or not await token_service.has_verified_sign_in(existing_id, db)
        )
        if not allowed:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Please update the app to sign in",
            )

    if existing_id is None:
        check_new_airline(request, verified)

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


def _flyfun_on() -> None:
    """The FlyFun routes don't exist until FLYFUN_SIGNIN is on."""
    if not settings.FLYFUN_SIGNIN:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Not Found")


async def _redeem(ticket: str, request: Request) -> flyfun_ticket.FlyFunUser:
    try:
        return await flyfun_ticket.redeem(ticket, client_key(request))
    except flyfun_ticket.InvalidTicket:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid ticket"
        ) from None
    except flyfun_ticket.TooManySignIns:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Too many sign-ins, please try again in a minute",
        ) from None
    except flyfun_ticket.FlyFunUnavailable:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="FlyFun sign-in is temporarily unavailable",
        ) from None


async def _airline_response(airline_id: int, db: AsyncSession) -> dict:
    row = (await db.execute(select(airlines).where(airlines.c.airline_id == airline_id))).first()
    airline_dict = dict(row._mapping)
    return Airline.model_validate(
        {
            **(airline_dict.get("json_data") or {}),
            "airline_id": airline_dict["airline_id"],
            "airline_identifier": airline_dict["airline_identifier"],
        }
    ).to_json()


# Declared before POST /{airline_identifier}, which would take "flyfun" as an identifier
@router.post("/flyfun", response_model=AirlineCreateResponse, status_code=status.HTTP_200_OK)
async def flyfun_sign_in(body: FlyFunSignIn, request: Request, db: DbSession):
    """
    Sign in with a FlyFun account: the body holds a 60 s ticket that FlyFun issued for
    boarding, redeemed at FlyFun. Gives the user's airline (the linked one, else their Apple
    airline, else a new one) and a token for it, as airline/create does with Apple.
    """
    _flyfun_on()
    user = await _redeem(body.ticket, request)
    try:
        await airline_link.follow_merged_accounts(user, db)
    except FlyFunUsersUnavailable:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="FlyFun sign-in is temporarily unavailable",
        ) from None
    airline_id = await airline_link.find_or_make_airline(user, body.airline_name, request, db)
    if body.airline_name is not None:
        await airline_link.rename(airline_id, body.airline_name, db)
    response = await _airline_response(airline_id, db)
    response["token"] = await token_service.issue_token(airline_id, db)
    await db.commit()  # airline, link and token together
    return response


@router.post("/unlink", response_model=AirlineCreateResponse, status_code=status.HTTP_200_OK)
async def unlink_flyfun(body: AppleProof, db: DbSession):
    """
    Take an airline back from the FlyFun account it is linked to, with a new Sign in with
    Apple of its owner, whatever the state of that account. Ends all the airline's tokens
    and gives a new one. 404 if the Apple user has no linked airline.
    """
    _flyfun_on()
    apple_identifier = await _apple_user(body.identity_token, body.nonce)
    airline_id = await db.scalar(
        select(airlines.c.airline_id).where(
            airlines.c.airline_identifier
            == airline_identifier_from_apple_identifier(apple_identifier)
        )
    )
    await db.rollback()  # unlink locks first
    if airline_id is None or not await airline_link.unlink(airline_id, db):
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="No airline connected to FlyFun"
        )
    response = await _airline_response(airline_id, db)
    response["token"] = await token_service.issue_token(airline_id, db)
    await db.commit()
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


@router.post("/{airline_identifier}/link", response_model=AirlineResponse)
async def link_flyfun(
    body: FlyFunLink, airline: CurrentAirline, request: Request, db: DbSession
):
    """
    Link this airline to a FlyFun account (for people who use Google or email on FlyFun),
    with a FlyFun ticket and an ffb_ token of the airline that is a few minutes old: its owner
    just signed in with Apple. 403 with an older one, before the ticket is used. 409 if the airline or the account
    is linked elsewhere, and nothing changes; an empty airline of the account is replaced.
    Tokens already issued keep working.
    """
    _flyfun_on()
    if airline.token_id is None:
        # The old unverified Apple-id Bearer proves nothing: anyone can send one
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Please update the app and sign in again",
        )
    if time.time() > airline.token_issued + airline_link.FRESH_TOKEN_S:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Sign in with Apple again to connect this airline",
        )
    user = await _redeem(body.ticket, request)
    replaced_key = await airline_link.link(airline.airline_id, user, db)
    await db.commit()
    if replaced_key is not None:
        SignatureService.delete_keys(replaced_key)
    return await _airline_response(airline.airline_id, db)


@router.get("/{airline_identifier}/keys")
async def get_airline_keys(
    airline: CurrentAirline,
    db: DbSession,
):
    """
    Get airline's public key.

    Matches PHP: GET /v1/airline/{airline_identifier}/keys
    Returns an object with 'baseName' and 'publicKey'.
    """
    key_name = airline_key_name(airline.airline_data)

    # Retrieve or create signature service for this airline
    try:
        # Creating a key pair takes a while: not in the event loop
        signer = await run_in_threadpool(SignatureService.retrieve_or_create, key_name)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid Airline",
        )
    
    return signer.export_public_keys()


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
    SignatureService.delete_keys(airline_key_name(airline.airline_data))

    return {
        "status": 1,
        "airline_identifier": airline.airline_identifier,
    }

