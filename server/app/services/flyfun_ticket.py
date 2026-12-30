"""
Redeem a FlyFun app ticket (flyfun-common designs/app-ticket.md, "Contract").

The app signs in to FlyFun, asks it for a 60-second ticket for "boarding" and sends us only
that ticket, in the body of its sign-in call. We redeem it at FlyFun over https and learn who
the user is. This server never sees the FlyFun login itself.

Never log the ticket: a ticket is a sign-in for 60 seconds.
"""

import logging
import re
from dataclasses import dataclass

import httpx

from app.config import settings
from app.core.limits import RateLimiter
from app.services.signature_service import KEY_NAME_PREFIX, is_safe_key_name

logger = logging.getLogger(__name__)

REDEEM_PATH = "/auth/app-ticket/redeem"
MAX_TICKET_LENGTH = 2048  # the contract's limit
TIMEOUT = httpx.Timeout(10.0, connect=5.0)

# A ticket is a JWT today, but the contract says opaque: only refuse what can't be one, so a
# junk request doesn't spend one of FlyFun's redeem calls (60 a minute for all of boarding)
_TICKET = re.compile(r"^[A-Za-z0-9._~+/=-]{16,2048}$")
_HANDLE = re.compile(r"^[0-9a-f]{64}$")

# FlyFun answers at most 60 redeem calls a minute from this server, whoever they are for.
# Without a limit here, one caller sending junk tickets would stop everyone else signing in.
# Refused tickets count more: a real user gets theirs right the first time.
redeem_calls = RateLimiter(10, 60)
refused_tickets = RateLimiter(3, 60)

# Replaced by tests with a fake FlyFun (tests/fake_flyfun.py)
transport: httpx.AsyncBaseTransport | None = None


class InvalidTicket(Exception):
    """FlyFun refused the ticket, or it can't be one: not signed in."""


class FlyFunUnavailable(Exception):
    """FlyFun can't be asked right now: not the caller's fault (503)."""


class TooManySignIns(Exception):
    """This caller tried too many tickets in a minute (429)."""


@dataclass(frozen=True)
class FlyFunUser:
    user_id: str
    provider: str
    # The Apple subject, only when the FlyFun account is an Apple one
    apple_sub: str | None
    # FlyFun's name for this user when we ask about them later (services/flyfun_users.py)
    handle: str


def looks_like_ticket(ticket: str) -> bool:
    return len(ticket) <= MAX_TICKET_LENGTH and _TICKET.fullmatch(ticket) is not None


async def post(path: str, body: dict) -> httpx.Response:
    """A call to FlyFun: TLS checked (httpx default), no redirects, no cookies, fixed address."""
    url = settings.FLYFUN_URL.rstrip("/") + path
    if not url.startswith("https://") and not settings.DEBUG:
        raise FlyFunUnavailable()  # also refused at startup (Settings.flyfun_problems)
    async with httpx.AsyncClient(
        transport=transport, timeout=TIMEOUT, follow_redirects=False, trust_env=False
    ) as client:
        return await client.post(url, json=body)


async def redeem(ticket: str, caller: str) -> FlyFunUser:
    """
    Who the ticket is for, according to FlyFun. Single use: FlyFun refuses it a second time.

    `caller` is the client's address (limits.client_key), for the per-caller limit.
    """
    if not looks_like_ticket(ticket):
        raise InvalidTicket()
    if refused_tickets.used(caller) >= refused_tickets.limit or not redeem_calls.allow(caller):
        raise TooManySignIns()

    try:
        response = await post(REDEEM_PATH, {"app": settings.FLYFUN_APP, "ticket": ticket})
    except httpx.HTTPError as e:
        logger.error("FlyFun ticket redeem failed: %s", type(e).__name__)
        raise FlyFunUnavailable() from e

    status = response.status_code
    if status == 200:
        return _parse_user(response)
    if status == 401:
        logger.info("FlyFun refused a ticket")
        refused_tickets.allow(caller)  # records it
        raise InvalidTicket()
    # 404 (boarding not listed at FlyFun), 422 (our request doesn't fit the contract), 429
    # (FlyFun's limit for this server), 5xx, a redirect: none says anything about the ticket
    logger.error("FlyFun ticket redeem answered %d", status)
    raise FlyFunUnavailable()


def _parse_user(response: httpx.Response) -> FlyFunUser:
    try:
        body = response.json()
        user_id, provider, handle = body["user_id"], body["provider"], body["handle"]
        sub = body.get("provider_sub")
    except (ValueError, KeyError, TypeError) as e:
        logger.error("FlyFun ticket redeem: unexpected answer")
        raise FlyFunUnavailable() from e
    valid = (
        isinstance(user_id, str)
        and 0 < len(user_id) <= 64
        and isinstance(provider, str)
        and (sub is None or isinstance(sub, str))
        and isinstance(handle, str)
        and _HANDLE.fullmatch(handle) is not None
    )
    if not valid:
        logger.error("FlyFun ticket redeem: unexpected answer")
        raise FlyFunUnavailable()
    # The Apple id also names key files and the airline identifier of old airlines: only a
    # well-formed one is matched against them
    apple_sub = (
        sub
        if provider == "apple"
        and sub
        and is_safe_key_name(sub)
        and not sub.startswith(KEY_NAME_PREFIX)
        else None
    )
    return FlyFunUser(user_id=user_id, provider=provider, apple_sub=apple_sub, handle=handle)
