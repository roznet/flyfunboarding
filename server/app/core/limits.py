"""
Limits on what a caller can send and create. Registration is open, so anybody can call the
API: these are far above real use (2026-12: at most 37 tickets and 29 flights per airline).
"""
import ipaddress
import time
from collections import OrderedDict, deque

from fastapi import HTTPException, Request, status
from sqlalchemy import Table, func, select
from sqlalchemy.ext.asyncio import AsyncSession
from starlette.responses import JSONResponse

MAX_BODY_BYTES = 64 * 1024

# Rows per airline
MAX_ROWS = {"Aircrafts": 500, "Passengers": 2000, "Flights": 5000, "Tickets": 10000}

# Text lengths
IDENTIFIER = 64
SHORT_TEXT = 50
TEXT = 100
NAME = 200


class BodySizeLimitMiddleware:
    """Answer 413 to requests with a body over MAX_BODY_BYTES, without reading it all."""

    def __init__(self, app, max_bytes: int = MAX_BODY_BYTES):
        self.app = app
        self.max_bytes = max_bytes

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)

        declared = dict(scope["headers"]).get(b"content-length", b"")
        too_large = declared.isdigit() and int(declared) > self.max_bytes

        # The length may be missing or wrong: read up to the limit, then replay it
        messages, size, more = [], 0, not too_large
        while more:
            message = await receive()
            messages.append(message)
            size += len(message.get("body", b""))
            too_large = size > self.max_bytes
            more = message["type"] == "http.request" and message.get("more_body", False)
            more = more and not too_large
        if too_large:
            response = JSONResponse(
                {"detail": "Request too large", "status_code": 413}, status_code=413
            )
            return await response(scope, receive, send)

        async def replay():
            return messages.pop(0) if messages else await receive()

        await self.app(scope, replay, send)


class RateLimiter:
    """At most `limit` events per key in `period` seconds. In memory: one server process."""

    def __init__(self, limit: int, period: float, max_keys: int = 10_000):
        self.limit, self.period, self.max_keys = limit, period, max_keys
        self._events: OrderedDict[str, deque[float]] = OrderedDict()

    def used(self, key: str) -> int:
        """Events of `key` in the current period, without adding one."""
        events = self._events.get(key)
        if not events:
            return 0
        cutoff = time.monotonic() - self.period
        return sum(1 for t in events if t > cutoff)

    def allow(self, key: str) -> bool:
        now = time.monotonic()
        events = self._events.setdefault(key, deque())
        self._events.move_to_end(key)
        while events and events[0] <= now - self.period:
            events.popleft()
        while len(self._events) > self.max_keys:
            self._events.popitem(last=False)
        if len(events) >= self.limit:
            return False
        events.append(now)
        return True


DAY = 24 * 3600
# New airlines per address. Signing in to an existing one doesn't count.
new_unverified_airlines = RateLimiter(5, DAY)
new_verified_airlines = RateLimiter(20, DAY)


def client_key(request: Request) -> str:
    """
    Who is calling: the address Caddy saw. X-Real-IP is set by Caddy, replacing any sent by
    the client, and the port is only reachable from the droplet. IPv6 callers have a whole
    /64, so that counts as one.
    """
    address = request.headers.get("x-real-ip") or (request.client.host if request.client else "")
    try:
        ip = ipaddress.ip_address(address)
    except ValueError:
        return "unknown"
    if ip.version == 6:
        return str(ipaddress.ip_network((ip, 64), strict=False))
    return str(ip)


def check_new_airline(request: Request, verified: bool) -> None:
    limiter = new_verified_airlines if verified else new_unverified_airlines
    if not limiter.allow(client_key(request)):
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Too many new airlines, please try again tomorrow",
        )


async def check_room(table: Table, airline_id: int, db: AsyncSession) -> None:
    """Refuse a new row once the airline has MAX_ROWS of them."""
    count = await db.scalar(
        select(func.count()).select_from(table).where(table.c.airline_id == airline_id)
    )
    if count >= MAX_ROWS[table.name]:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=f"Too many {table.name.lower()}, please delete some first",
        )
