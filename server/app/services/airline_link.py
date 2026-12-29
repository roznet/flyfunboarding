"""
Airlines that belong to a FlyFun user (issue #22): the link, the sign-in that finds or makes
the user's airline, and the end of access when the FlyFun user goes away.

The rules are in designs/server-architecture.md, "FlyFun sign-in".
"""

import asyncio
import hashlib
import logging
import math
import secrets
import time

from fastapi import HTTPException, Request, status
from sqlalchemy import delete, func, insert, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import settings
from app.core.limits import check_new_airline
from app.database.tables import (
    TABLE_CONFIG,
    airline_users,
    airlines,
    metadata,
)
from app.services import flyfun_users
from app.services.flyfun_ticket import FlyFunUser
from app.services.signature_service import KEY_NAME_PREFIX, SignatureService, airline_key_name

logger = logging.getLogger(__name__)

DEFAULT_AIRLINE_NAME = "My Airline"
DAY = 24 * 3600


def apple_airline_identifier(apple_identifier: str) -> str:
    """Identifier of an airline made by Sign in with Apple. Matches PHP: sha1($identifier)."""
    return hashlib.sha1(apple_identifier.encode()).hexdigest()


# --- The link ----------------------------------------------------------------------------


async def link_of_airline(airline_id: int, db: AsyncSession) -> tuple[str, int] | None:
    """(FlyFun user id, link created as epoch seconds), or None if the airline isn't linked."""
    query = select(airline_users.c.user_id, func.unix_timestamp(airline_users.c.created)).where(
        airline_users.c.airline_id == airline_id
    )
    row = (await db.execute(query)).first()
    return None if row is None else (row[0], int(row[1]))


async def airline_of_user(user_id: str, db: AsyncSession) -> int | None:
    query = select(airline_users.c.airline_id).where(airline_users.c.user_id == user_id)
    return await db.scalar(query)


async def is_empty(airline_id: int, db: AsyncSession) -> bool:
    """No aircraft, passenger, flight or ticket: nothing would be lost by deleting it."""
    for name in TABLE_CONFIG:
        table = metadata.tables[name]
        found = await db.scalar(
            select(table.c.airline_id).where(table.c.airline_id == airline_id).limit(1)
        )
        if found is not None:
            return False
    return True


async def delete_airline(airline_id: int, db: AsyncSession) -> str:
    """Delete the airline (data, tokens and link by cascade). Returns its key name. No commit."""
    json_data = await db.scalar(
        select(airlines.c.json_data).where(airlines.c.airline_id == airline_id)
    )
    await db.execute(delete(airlines).where(airlines.c.airline_id == airline_id))
    return airline_key_name(json_data or {})


# --- Access of a linked airline ----------------------------------------------------------


def _unauthorized(detail: str = "Please sign in again") -> HTTPException:
    return HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail=detail)


async def check_linked_access(
    airline_id: int, token: tuple[int, int] | None, db: AsyncSession
) -> None:
    """
    For an airline linked to a FlyFun user, on every request: the token is an `ffb_` one, is
    under LINKED_TOKEN_DAYS old (counted from the link for tokens issued before it), and the
    FlyFun user exists, is approved and hasn't signed out everywhere since it was issued.
    Nothing to check for an airline that isn't linked.
    """
    link = await link_of_airline(airline_id, db)
    if link is None:
        return
    user_id, linked_at = link
    if token is None:
        raise _unauthorized()  # the old unverified Apple-id Bearer proves nothing here
    _, issued_at = token
    if time.time() > max(issued_at, linked_at) + settings.LINKED_TOKEN_DAYS * DAY:
        raise _unauthorized()

    if not flyfun_users.configured():
        if settings.DEBUG:
            return  # optional locally (Settings.flyfun_problems refuses it in production)
        raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, "Sign-in is unavailable")
    try:
        state = await flyfun_users.user_state(user_id)
    except flyfun_users.FlyFunUsersUnavailable:
        raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, "Sign-in is unavailable") from None
    if state is None or not state.approved:
        raise _unauthorized()
    if state.valid_after is not None and math.floor(issued_at) < state.valid_after:
        raise _unauthorized()


# --- Sign-in -----------------------------------------------------------------------------


async def _insert_link(airline_id: int, user_id: str, db: AsyncSession) -> bool:
    """Link inside the open transaction; False if the airline or the user is already linked."""
    try:
        async with db.begin_nested():
            await db.execute(insert(airline_users).values(airline_id=airline_id, user_id=user_id))
    except IntegrityError:
        return False
    return True


async def _new_airline(name: str, db: AsyncSession) -> int:
    """A new airline with a random identifier and key name, never derived from the user id."""
    result = await db.execute(
        insert(airlines).values(
            airline_identifier=secrets.token_hex(20),  # same shape as sha1 hex
            json_data={"airline_name": name, "key_name": KEY_NAME_PREFIX + secrets.token_hex(16)},
        )
    )
    return result.inserted_primary_key[0]


async def find_or_make_airline(
    user: FlyFunUser, airline_name: str | None, request: Request, db: AsyncSession
) -> int:
    """
    The airline of a FlyFun user, in this order: the linked one; else the Apple airline of the
    same Apple id (linked now); else a new one. Two sign-ins at the same moment give one
    airline: the link's unique keys decide, and the loser rolls back and starts again, in a
    new transaction that sees the winner's rows (InnoDB's REPEATABLE READ keeps the first
    snapshot until then). Called first in its transaction. No commit.
    """
    for _ in range(3):
        airline_id = await airline_of_user(user.user_id, db)
        if airline_id is not None:
            return airline_id

        if user.apple_sub:
            apple_airline = await db.scalar(
                select(airlines.c.airline_id).where(
                    airlines.c.airline_identifier == apple_airline_identifier(user.apple_sub)
                )
            )
            if apple_airline is not None and await link_of_airline(apple_airline, db) is None:
                if await _insert_link(apple_airline, user.user_id, db):
                    return apple_airline
                await db.rollback()  # someone linked it meanwhile: look again
                continue

        check_new_airline(request, verified=True)
        try:
            async with db.begin_nested():
                airline_id = await _new_airline(airline_name or DEFAULT_AIRLINE_NAME, db)
                await db.execute(
                    insert(airline_users).values(airline_id=airline_id, user_id=user.user_id)
                )
        except IntegrityError:
            await db.rollback()  # the other sign-in made it: look again
            continue
        return airline_id
    raise HTTPException(status.HTTP_409_CONFLICT, "Please try again")


async def rename(airline_id: int, airline_name: str, db: AsyncSession) -> None:
    json_data = await db.scalar(
        select(airlines.c.json_data).where(airlines.c.airline_id == airline_id)
    )
    await db.execute(
        update(airlines)
        .where(airlines.c.airline_id == airline_id)
        .values(json_data={**(json_data or {}), "airline_name": airline_name})
    )


# --- Link an existing airline -------------------------------------------------------------


async def link(airline_id: int, user: FlyFunUser, db: AsyncSession) -> str | None:
    """
    Link the airline to the user. 409 if either is linked elsewhere, and nothing changes;
    but a brand-new empty airline of the user is replaced. Returns the key name of the
    airline that was replaced, for its files to go once committed. No commit.
    """
    current = await link_of_airline(airline_id, db)
    if current is not None:
        if current[0] == user.user_id:
            return None  # already done
        raise HTTPException(status.HTTP_409_CONFLICT, "This airline belongs to another account")

    replaced = None
    other = await airline_of_user(user.user_id, db)
    if other is not None:
        # Lock it first: an aircraft or passenger added meanwhile (FK to this row) waits, so
        # "empty" stays true until it is deleted
        await db.execute(
            select(airlines.c.airline_id).where(airlines.c.airline_id == other).with_for_update()
        )
        if not await is_empty(other, db):
            raise HTTPException(status.HTTP_409_CONFLICT, "This account already has an airline")
        replaced = await delete_airline(other, db)

    if not await _insert_link(airline_id, user.user_id, db):
        await db.rollback()  # the empty airline stays too
        raise HTTPException(status.HTTP_409_CONFLICT, "Please try again")
    return replaced


# --- Airlines of deleted FlyFun users -----------------------------------------------------


# FlyFun user id -> when this process first saw it missing (time.time()). In memory: a
# restart starts the wait again, which only delays a deletion.
_missing_since: dict[str, float] = {}
CONFIRM_AFTER = 20 * 3600  # a user must still be missing on the next daily run


async def delete_orphans(db: AsyncSession, now: float | None = None) -> int:
    """
    Delete the airlines (data and key files) of FlyFun users that no longer exist, once
    they have been missing on two runs at least CONFIRM_AFTER apart. Losing an airline's
    keys can't be undone, so this deletes nothing when the answer looks wrong:
    - FlyFun's users can't be read, or the table looks empty;
    - none of our linked users is there (a wrong FLYFUN_DB_NAME, another app's users);
    - more than a quarter of the links (at least one) would go at once.
    Returns how many went.
    """
    now = time.time() if now is None else now
    links = (await db.execute(select(airline_users.c.airline_id, airline_users.c.user_id))).all()
    if not links:
        return 0
    try:
        total, found = await flyfun_users.existing_ids([row.user_id for row in links])
    except flyfun_users.FlyFunUsersUnavailable:
        return 0
    if total == 0 or not found:
        logger.error("FlyFun users look empty or unrelated: no airline deleted")
        return 0
    missing = [row for row in links if row.user_id not in found]
    for key in [key for key in _missing_since if key in found]:
        del _missing_since[key]  # back (or never really gone)
    if len(missing) > max(1, len(links) // 4):
        logger.error(
            "%d of %d linked airlines have no FlyFun user: too many, none deleted",
            len(missing),
            len(links),
        )
        return 0
    gone = []
    for row in missing:
        first_seen = _missing_since.setdefault(row.user_id, now)
        if now - first_seen >= CONFIRM_AFTER:
            gone.append(row.airline_id)
            del _missing_since[row.user_id]
    for airline_id in gone:
        key_name = await delete_airline(airline_id, db)
        await db.commit()
        SignatureService.delete_keys(key_name)
    if gone:
        logger.info("Deleted %d airlines of deleted FlyFun users", len(gone))
    return len(gone)


async def run_cleanup_daily(session_factory) -> None:
    """At startup, then once a day. One server process, so one loop."""
    while True:
        try:
            async with session_factory() as db:
                await delete_orphans(db)
        except asyncio.CancelledError:
            raise
        except Exception as e:  # never stop the loop, never log the message
            logger.error("Cleanup of deleted FlyFun users failed: %s", type(e).__name__)
        await asyncio.sleep(DAY)
