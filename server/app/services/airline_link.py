"""
Airlines that belong to a FlyFun user (issue #22): the link, the sign-in that finds or makes
the user's airline, and the end of access when the FlyFun user goes away.

The rules are in designs/server-architecture.md, "FlyFun sign-in".
"""

import asyncio
import hashlib
import logging
import secrets
import time

from fastapi import HTTPException, Request, status
from sqlalchemy import Row, and_, delete, func, insert, select, update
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
from app.services import flyfun_users, token_service
from app.services.flyfun_ticket import FlyFunUser
from app.services.flyfun_users import UserState
from app.services.signature_service import KEY_NAME_PREFIX, SignatureService, airline_key_name

logger = logging.getLogger(__name__)

DEFAULT_AIRLINE_NAME = "My Airline"
HOUR = 3600
DAY = 24 * HOUR

# How recently the owner must have signed in with Apple to link the airline
FRESH_TOKEN_S = 10 * 60
# Access goes on with FlyFun's last answer while it can't be asked, but not for ever
STALE_AFTER_S = 7 * DAY
# FlyFun must still say "deleted" this long after the first time
CONFIRM_AFTER_S = 20 * HOUR

# One refresh at a time: the hourly loop and a sign-in (follow_merged_accounts) both run it,
# and both write `checked` and `deleted_since`. One server process, so a process lock is enough
_refresh_lock = asyncio.Lock()


def apple_airline_identifier(apple_identifier: str) -> str:
    """Identifier of an airline made by Sign in with Apple. Matches PHP: sha1($identifier)."""
    return hashlib.sha1(apple_identifier.encode()).hexdigest()


# --- The link ----------------------------------------------------------------------------


async def link_of_airline(airline_id: int, db: AsyncSession) -> Row | None:
    """The airline's link, with `linked` (epoch seconds), or None if it isn't linked."""
    query = select(
        airline_users, func.unix_timestamp(airline_users.c.created).label("linked")
    ).where(airline_users.c.airline_id == airline_id)
    return (await db.execute(query)).first()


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
    under LINKED_TOKEN_DAYS old (counted from the link for tokens issued before it), and by
    FlyFun's last answer (`refresh`, hourly) the user exists, is approved and hasn't signed
    out everywhere since it was issued. Nothing to check for an airline that isn't linked.
    """
    link = await link_of_airline(airline_id, db)
    if link is None:
        return
    if token is None:
        raise _unauthorized()  # the old unverified Apple-id Bearer proves nothing here
    _, issued_at = token
    now = time.time()
    if now > max(issued_at, link.linked) + settings.LINKED_TOKEN_DAYS * DAY:
        raise _unauthorized()
    if link.state != flyfun_users.ACTIVE:
        raise _unauthorized()
    if link.valid_after is not None and issued_at < link.valid_after:
        raise _unauthorized()
    # With FlyFun sign-in turned off nobody asks any more: the last answer stays
    asking = settings.FLYFUN_SIGNIN and not settings.DEBUG
    if asking and now > link.checked + STALE_AFTER_S:
        raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, "Sign-in is unavailable")


# --- Sign-in -----------------------------------------------------------------------------


def _answer(user: FlyFunUser) -> dict:
    """What a redeemed ticket says about the link: the user is there and approved."""
    return {
        "handle": user.handle,
        "state": flyfun_users.ACTIVE,
        "checked": int(time.time()),
        "deleted_since": None,
    }


async def _insert_link(airline_id: int, user: FlyFunUser, db: AsyncSession) -> bool:
    """Link inside the open transaction; False if the airline or the user is already linked."""
    try:
        async with db.begin_nested():
            await db.execute(
                insert(airline_users).values(
                    airline_id=airline_id, user_id=user.user_id, **_answer(user)
                )
            )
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
            await db.execute(
                update(airline_users)
                .where(airline_users.c.user_id == user.user_id)
                .values(**_answer(user))
            )
            return airline_id

        if user.apple_sub:
            apple_airline = await db.scalar(
                select(airlines.c.airline_id).where(
                    airlines.c.airline_identifier == apple_airline_identifier(user.apple_sub)
                )
            )
            if apple_airline is not None and await link_of_airline(apple_airline, db) is None:
                if await _insert_link(apple_airline, user, db):
                    return apple_airline
                await db.rollback()  # someone linked it meanwhile: look again
                continue

        check_new_airline(request, verified=True)
        try:
            async with db.begin_nested():
                airline_id = await _new_airline(airline_name or DEFAULT_AIRLINE_NAME, db)
                await db.execute(
                    insert(airline_users).values(
                        airline_id=airline_id, user_id=user.user_id, **_answer(user)
                    )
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


async def _lock_airlines(ids: list[int], db: AsyncSession) -> None:
    """
    Wait for whoever is adding to these airlines (a new row takes a lock on its airline), and
    keep new ones waiting. First in the transaction: a plain read before it would fix what
    later reads see (REPEATABLE READ), and hide what was added while waiting.
    """
    await db.execute(
        select(airlines.c.airline_id)
        .where(airlines.c.airline_id.in_(ids))
        .order_by(airlines.c.airline_id)
        .with_for_update()
    )


async def link(airline_id: int, user: FlyFunUser, db: AsyncSession) -> str | None:
    """
    Link the airline to the user. 409 if either is linked elsewhere, and nothing changes;
    but a brand-new empty airline of the user is replaced. Returns the key name of the
    airline that was replaced, for its files to go once committed. No commit.
    """
    await db.rollback()  # what the request read before asking FlyFun is old by now
    other = await airline_of_user(user.user_id, db)
    await db.rollback()
    await _lock_airlines([airline_id] + ([other] if other is not None else []), db)

    current = await link_of_airline(airline_id, db)
    if current is not None:
        if current.user_id == user.user_id:
            return None  # already done
        raise HTTPException(status.HTTP_409_CONFLICT, "This airline belongs to another account")
    if await airline_of_user(user.user_id, db) != other:
        raise HTTPException(status.HTTP_409_CONFLICT, "Please try again")

    replaced = None
    if other is not None:
        if not await is_empty(other, db):
            raise HTTPException(status.HTTP_409_CONFLICT, "This account already has an airline")
        replaced = await delete_airline(other, db)

    if not await _insert_link(airline_id, user, db):
        await db.rollback()  # the empty airline stays too
        raise HTTPException(status.HTTP_409_CONFLICT, "Please try again")
    return replaced


async def unlink(airline_id: int, db: AsyncSession) -> bool:
    """
    Take the airline back from its FlyFun user, and end all its tokens: whoever linked it had
    one. False if it isn't linked. The caller has checked the owner's Apple sign-in. No commit.
    """
    await _lock_airlines([airline_id], db)
    result = await db.execute(delete(airline_users).where(airline_users.c.airline_id == airline_id))
    if result.rowcount == 0:
        return False
    await token_service.revoke_all_tokens(airline_id, db)
    return True


# --- What became of our FlyFun users ------------------------------------------------------


async def refresh(db: AsyncSession, now: float | None = None) -> int:
    """
    Ask FlyFun about every linked user and keep the answers, which check_linked_access reads.

    An airline is deleted (data and key files) only when FlyFun says its user's account was
    deleted, and says so again CONFIRM_AFTER_S later: losing the keys can't be undone. No
    answer, or "unknown", deletes nothing. A merged account isn't a deleted one: FlyFun
    answers with the user it became, and the link follows. Returns how many airlines went.
    Raises FlyFunUsersUnavailable. Waits for a refresh under way to end, then asks again.
    """
    async with _refresh_lock:
        return await _refresh(db, now)


async def _refresh(db: AsyncSession, now: float | None) -> int:
    now = int(time.time() if now is None else now)
    links = (await db.execute(select(airline_users).where(airline_users.c.handle != ""))).all()
    await db.rollback()  # no open transaction while FlyFun answers
    if not links:
        return 0
    states = await flyfun_users.user_states([row.handle for row in links])
    waiting = sum(states[row.handle].state == flyfun_users.DELETED for row in links)
    if waiting:
        # Time to look before the keys are gone (designs/deployment.md)
        logger.warning(
            "FlyFun says %d of %d linked users are deleted: their airlines go after %d hours",
            waiting,
            len(links),
            CONFIRM_AFTER_S // HOUR,
        )
    gone = 0
    for row in links:
        gone += await _keep_answer(row, states[row.handle], now, db)
    if gone:
        logger.info("Deleted %d airlines of deleted FlyFun users", gone)
    return gone


async def _keep_answer(row: Row, answer: UserState, now: int, db: AsyncSession) -> bool:
    """Store the answer about one link; True if its airline was deleted. Commits."""
    # Unless the airline was unlinked, or its user signed in, after we asked
    same = and_(
        airline_users.c.airline_id == row.airline_id,
        airline_users.c.handle == row.handle,
        airline_users.c.checked <= now,
    )
    values = {"state": answer.state, "checked": now, "deleted_since": None}
    if answer.state == flyfun_users.DELETED:
        values["deleted_since"] = now if row.deleted_since is None else row.deleted_since
    if answer.user_id is not None:
        values["valid_after"] = answer.valid_after

    if answer.state == flyfun_users.DELETED and now - values["deleted_since"] >= CONFIRM_AFTER_S:
        await _lock_airlines([row.airline_id], db)
        if await db.scalar(select(airline_users.c.airline_id).where(same)) is not None:
            key_name = await delete_airline(row.airline_id, db)
            await db.commit()
            SignatureService.delete_keys(key_name)
            return True
    await db.execute(update(airline_users).where(same).values(**values))
    await db.commit()

    if answer.user_id not in (None, row.user_id):
        try:
            await db.execute(update(airline_users).where(same).values(user_id=answer.user_id))
            await db.commit()
            logger.info("A link follows a merged FlyFun account")
        except IntegrityError:
            # That user has an airline too: both stay, this one for the devices it is on
            await db.rollback()
    return False


async def follow_merged_accounts(user: FlyFunUser, db: AsyncSession) -> None:
    """
    Before a user without an airline gets a new one: FlyFun may have merged into this account
    another one that has an airline, since the last hourly refresh.
    """
    if await airline_of_user(user.user_id, db) is None:
        await refresh(db)
    await db.rollback()  # find_or_make_airline comes first in its transaction


async def run_refresh_hourly(session_factory) -> None:
    """At startup, then every hour. One server process, so one loop."""
    while True:
        try:
            async with session_factory() as db:
                await refresh(db)
        except asyncio.CancelledError:
            raise
        except Exception as e:  # never stop the loop, never log the message
            logger.error("Refresh of FlyFun users failed: %s", type(e).__name__)
        await asyncio.sleep(HOUR)
