"""
A fake FlyFun for the sign-in tests, following flyfun-common designs/app-ticket.md,
"Contract" (POST /auth/app-ticket/redeem and /auth/app-ticket/users). Users are invented,
in a `users` table of the test database.
"""

import json
import math
import secrets
import time
import uuid
from datetime import UTC, datetime

import httpx
from sqlalchemy import text

TICKET_LIFETIME = 60

CREATE_USERS = """
CREATE TABLE IF NOT EXISTS users (
    id VARCHAR(64) PRIMARY KEY,
    provider VARCHAR(32) NOT NULL DEFAULT 'local',
    provider_sub VARCHAR(256) NOT NULL DEFAULT '',
    email VARCHAR(256) NOT NULL DEFAULT '',
    approved BOOLEAN NOT NULL DEFAULT TRUE,
    tokens_valid_after DATETIME NULL
)
"""


class FakeFlyFun:
    def __init__(self, conn_factory):
        self._conn = conn_factory  # async context manager giving a connection (engine.begin)
        self.tickets: dict[str, dict] = {}
        self.audiences = {"boarding"}
        self.answer: int | None = None  # force a status (404, 429, 500, 302...)
        self.down = False  # connection refused
        self.body: object | None = None  # force a 200 body
        self.redeem_calls = 0
        self.handles: dict[str, str] = {}  # handle -> user id
        self.users_calls: list[list[str]] = []
        self.users_answer: int | None = None  # force a status
        self.users_body: object | None = None  # force a 200 body

    # --- Users, in the users table ---

    async def add_user(self, provider="email", provider_sub="", approved=True) -> str:
        user_id = str(uuid.uuid4())
        async with self._conn() as conn:
            await conn.execute(
                text(
                    "INSERT INTO users (id, provider, provider_sub, email, approved) "
                    "VALUES (:id, :provider, :sub, :email, :approved)"
                ),
                {
                    "id": user_id,
                    "provider": provider,
                    "sub": provider_sub,
                    "email": f"{user_id[:8]}@example.invalid",
                    "approved": approved,
                },
            )
        return user_id

    async def set_user(self, user_id, **values):
        sets = ", ".join(f"{key} = :{key}" for key in values)
        async with self._conn() as conn:
            await conn.execute(
                text(f"UPDATE users SET {sets} WHERE id = :id"), {**values, "id": user_id}
            )

    async def delete_user(self, user_id):
        async with self._conn() as conn:
            await conn.execute(text("DELETE FROM users WHERE id = :id"), {"id": user_id})

    async def merge(self, absorbed, survivor):
        """As weather's merge_users.py: the handles move, then the user goes."""
        for handle, user_id in self.handles.items():
            if user_id == absorbed:
                self.handles[handle] = survivor
        await self.delete_user(absorbed)

    def handle(self, user_id) -> str:
        for handle, known in self.handles.items():
            if known == user_id:
                return handle
        handle = secrets.token_hex(32)
        self.handles[handle] = user_id
        return handle

    async def log_out_everywhere(self, user_id):
        """As flyfun-common bump_session_epoch: the start of the next whole second."""
        epoch = datetime.fromtimestamp(math.floor(time.time()) + 1, tz=UTC)
        await self.set_user(user_id, tokens_valid_after=epoch.replace(tzinfo=None))

    async def _user(self, user_id):
        async with self._conn() as conn:
            row = (
                await conn.execute(
                    text(
                        "SELECT provider, provider_sub, approved, tokens_valid_after"
                        " FROM users WHERE id = :id"
                    ),
                    {"id": user_id},
                )
            ).first()
        return row

    # --- Tickets ---

    def ticket(self, user_id, app="boarding", age=0.0) -> str:
        """What POST /auth/app-ticket would give the app (issued `age` seconds ago)."""
        ticket = "fake." + secrets.token_urlsafe(48)
        self.tickets[ticket] = {"uid": user_id, "aud": app, "iat": time.time() - age, "used": False}
        return ticket

    async def handler(self, request: httpx.Request) -> httpx.Response:
        if self.down:
            raise httpx.ConnectError("refused", request=request)
        assert request.url.scheme == "https"
        assert "authorization" not in request.headers and "cookie" not in request.headers
        if request.url.path == "/auth/app-ticket/users":
            return await self.users(json.loads(request.content))
        assert request.url.path == "/auth/app-ticket/redeem"
        self.redeem_calls += 1
        if self.answer is not None:
            return httpx.Response(self.answer, json={"detail": "forced"})
        if not self.audiences:
            return httpx.Response(404, json={"detail": "Not Found"})
        try:
            body = json.loads(request.content)
            app, ticket = body["app"], body["ticket"]
        except (ValueError, KeyError):
            return httpx.Response(422, json={"detail": "bad body"})
        if not isinstance(ticket, str) or len(ticket) > 2048:
            return httpx.Response(422, json={"detail": "bad body"})
        if self.body is not None:
            return httpx.Response(200, json=self.body)

        refused = httpx.Response(401, json={"detail": "Invalid ticket"})
        found = self.tickets.get(ticket)
        if app not in self.audiences or found is None or found["aud"] != app:
            return refused
        if found["used"] or time.time() > found["iat"] + TICKET_LIFETIME:
            return refused
        found["used"] = True
        user = await self._user(found["uid"])
        if user is None or not user.approved:
            return refused
        if user.tokens_valid_after is not None:
            epoch = math.ceil(user.tokens_valid_after.replace(tzinfo=UTC).timestamp())
            if math.floor(found["iat"]) < epoch:
                return refused
        return httpx.Response(
            200,
            json={
                "user_id": found["uid"],
                "provider": user.provider,
                "provider_sub": user.provider_sub if user.provider == "apple" else None,
                "handle": self.handle(found["uid"]),
            },
            headers={"Cache-Control": "no-store"},
        )

    async def users(self, body) -> httpx.Response:
        assert body["app"] == "boarding" and 1 <= len(body["handles"]) <= 500
        self.users_calls.append(body["handles"])
        if self.users_answer is not None:
            return httpx.Response(self.users_answer, json={"detail": "forced"})
        if self.users_body is not None:
            return httpx.Response(200, json=self.users_body)
        states = {}
        for handle in body["handles"]:
            user_id = self.handles.get(handle)
            user = None if user_id is None else await self._user(user_id)
            if user_id is None:
                states[handle] = {"state": "unknown"}
            elif user is None:
                states[handle] = {"state": "deleted"}
            else:
                epoch = user.tokens_valid_after
                states[handle] = {
                    "state": "active" if user.approved else "suspended",
                    "user_id": user_id,
                    "valid_after": epoch
                    and math.ceil(epoch.replace(tzinfo=UTC).timestamp()),
                }
        return httpx.Response(200, json={"users": states})

    def transport(self) -> httpx.MockTransport:
        return httpx.MockTransport(self.handler)
