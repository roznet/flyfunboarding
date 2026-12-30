"""
What became of our FlyFun users (flyfun-common designs/app-ticket.md, "Contract",
POST /auth/app-ticket/users): asked over https with the handles FlyFun gave us at sign-in.
This server has no access to FlyFun's database.
"""

import logging
from dataclasses import dataclass

import httpx

from app.config import settings
from app.services import flyfun_ticket

logger = logging.getLogger(__name__)

USERS_PATH = "/auth/app-ticket/users"
MAX_HANDLES = 500  # the contract's limit for one call

ACTIVE, SUSPENDED, DELETED, UNKNOWN = "active", "suspended", "deleted", "unknown"


class FlyFunUsersUnavailable(Exception):
    """FlyFun can't be asked, or its answer makes no sense: nothing is known, change nothing."""


@dataclass(frozen=True)
class UserState:
    state: str
    # Only for active and suspended. user_id is another one after FlyFun merged two accounts
    user_id: str | None = None
    # "Log out everywhere": sessions issued before this epoch second are over
    valid_after: int | None = None


async def user_states(handles: list[str]) -> dict[str, UserState]:
    """The state of each handle. All of them, or FlyFunUsersUnavailable."""
    states: dict[str, UserState] = {}
    for start in range(0, len(handles), MAX_HANDLES):
        chunk = handles[start : start + MAX_HANDLES]
        try:
            response = await flyfun_ticket.post(
                USERS_PATH, {"app": settings.FLYFUN_APP, "handles": chunk}
            )
        except (httpx.HTTPError, flyfun_ticket.FlyFunUnavailable) as e:
            logger.error("FlyFun users not read: %s", type(e).__name__)
            raise FlyFunUsersUnavailable() from e
        if response.status_code != 200:
            logger.error("FlyFun users not read: answered %d", response.status_code)
            raise FlyFunUsersUnavailable()
        try:
            users = response.json()["users"]
            states.update({handle: _parse(users[handle]) for handle in chunk})
        except (ValueError, KeyError, TypeError) as e:
            logger.error("FlyFun users not read: unexpected answer")
            raise FlyFunUsersUnavailable() from e
    return states


def _parse(entry: dict) -> UserState:
    state = entry["state"]
    if state in (DELETED, UNKNOWN):
        return UserState(state)
    if state not in (ACTIVE, SUSPENDED):
        raise ValueError("state")
    user_id, valid_after = entry["user_id"], entry["valid_after"]
    if not isinstance(user_id, str) or not 0 < len(user_id) <= 64:
        raise ValueError("user_id")
    if valid_after is not None and type(valid_after) is not int:
        raise ValueError("valid_after")
    return UserState(state, user_id, valid_after)
