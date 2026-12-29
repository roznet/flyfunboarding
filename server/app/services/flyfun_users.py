"""
Read-only view of FlyFun's users table, to end the access of linked airlines whose FlyFun
user was deleted, suspended or signed out everywhere (issue #22, "Ending access").

The MySQL user behind FLYFUN_DB_* may read three columns and nothing else:

    GRANT SELECT (id, approved, tokens_valid_after) ON <flyfun db>.users TO <boarding user>;

so every query here names only those columns. Never the shared database user.
"""

import logging
import math
import os
from dataclasses import dataclass
from datetime import UTC, datetime

from sqlalchemy import Boolean, Column, DateTime, MetaData, String, Table, func, select
from sqlalchemy.ext.asyncio import AsyncEngine, create_async_engine
from sqlalchemy.pool import NullPool

from app.config import settings

logger = logging.getLogger(__name__)

# FlyFun's table (flyfun-common UserRow), only the columns we may read
users = Table(
    "users",
    MetaData(),
    Column("id", String(64), primary_key=True),
    Column("approved", Boolean),
    Column("tokens_valid_after", DateTime),  # naive UTC in MySQL
)

_engine: AsyncEngine | None = None


class FlyFunUsersUnavailable(Exception):
    """FlyFun's users can't be read: refuse rather than guess (503)."""


@dataclass(frozen=True)
class UserState:
    approved: bool
    # "Log out everywhere": whole epoch seconds, rounded up as flyfun-common does
    # (_epoch_second), so a token issued in the same second counts as before
    valid_after: int | None


def configured() -> bool:
    return settings.flyfun_users_configured


def engine() -> AsyncEngine:
    global _engine
    if _engine is None:
        testing = os.environ.get("PYTEST_CURRENT_TEST") is not None
        _engine = create_async_engine(
            settings.get_flyfun_users_url(),
            hide_parameters=True,
            # Every request on a linked airline waits for it: fail fast (503) if it hangs
            connect_args={"connect_timeout": 5},
            **({"poolclass": NullPool} if testing else {"pool_pre_ping": True, "pool_size": 2}),
        )
    return _engine


async def dispose() -> None:
    global _engine
    if _engine is not None:
        await _engine.dispose()
        _engine = None


def _epoch_second(value: datetime | None) -> int | None:
    if value is None:
        return None
    if value.tzinfo is None:
        value = value.replace(tzinfo=UTC)
    return math.ceil(value.timestamp())


async def user_state(user_id: str) -> UserState | None:
    """The user's state, or None if FlyFun has no such user."""
    try:
        async with engine().connect() as conn:
            row = (
                await conn.execute(
                    select(users.c.approved, users.c.tokens_valid_after).where(
                        users.c.id == user_id
                    )
                )
            ).first()
    except Exception as e:
        logger.error("FlyFun users unreadable: %s", type(e).__name__)
        raise FlyFunUsersUnavailable() from e
    if row is None:
        return None
    return UserState(approved=bool(row.approved), valid_after=_epoch_second(row.tokens_valid_after))


async def existing_ids(user_ids: list[str]) -> tuple[int, set[str]]:
    """(how many users FlyFun has, which of user_ids exist). Raises if unreadable."""
    try:
        async with engine().connect() as conn:
            total = await conn.scalar(select(func.count(users.c.id)))
            found: set[str] = set()
            for start in range(0, len(user_ids), 500):
                chunk = user_ids[start : start + 500]
                rows = await conn.execute(select(users.c.id).where(users.c.id.in_(chunk)))
                found.update(row.id for row in rows)
    except Exception as e:
        logger.error("FlyFun users unreadable: %s", type(e).__name__)
        raise FlyFunUsersUnavailable() from e
    return int(total or 0), found
