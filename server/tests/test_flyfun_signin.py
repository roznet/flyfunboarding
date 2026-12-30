"""
FlyFun sign-in (issue #22) against a fake FlyFun (tests/fake_flyfun.py): ticket sign-in,
linking, refusals, the end of access, and the cleanup of deleted users. All data is invented.
"""

import asyncio
import logging
import re
import secrets
import time
import uuid

import pytest
from sqlalchemy import select, text
from sqlalchemy.exc import DBAPIError

from app.config import Settings, settings
from app.database.connection import AsyncSessionLocal, engine
from app.database.tables import airline_users, airlines
from app.services import airline_link, flyfun_ticket, flyfun_users
from tests.airline_helper import FLIGHT
from tests.fake_flyfun import CREATE_USERS, FakeFlyFun
from tests.test_apple_signin import NONCE, identity_token
from tests.test_apple_signin import setup as apple_setup  # noqa: F401 (autouse fixture)

DAY = 24 * 3600


@pytest.fixture
async def flyfun(monkeypatch, tmp_path, client):
    """FlyFun sign-in on, FlyFun's users in this test database, its redeem faked."""
    monkeypatch.setattr(settings, "FLYFUN_SIGNIN", True)
    monkeypatch.setattr(settings, "FLYFUN_URL", "https://flyfun.example.invalid")
    for name in ("HOST", "PORT", "USER", "PASSWORD", "NAME"):
        monkeypatch.setattr(settings, f"FLYFUN_DB_{name}", getattr(settings, f"DB_{name}"))
    monkeypatch.setattr(settings, "KEYS_PATH", tmp_path / "keys")
    await flyfun_users.dispose()
    async with engine.begin() as conn:
        await conn.execute(text(CREATE_USERS))
    fake = FakeFlyFun(engine.begin)
    monkeypatch.setattr(flyfun_ticket, "transport", fake.transport())
    flyfun_ticket.redeem_calls._events.clear()
    flyfun_ticket.refused_tickets._events.clear()
    airline_link._missing_since.clear()
    yield fake
    await flyfun_users.dispose()


def bearer(token):
    return {"Authorization": f"Bearer {token}"}


async def sign_in(client, api, ticket, expect=200, **extra):
    response = await client.post(f"{api}/airline/flyfun", json={"ticket": ticket, **extra})
    assert response.status_code == expect, response.text
    return response.json()


async def get(client, api, airline, token):
    response = await client.get(
        f"{api}/airline/{airline['airline_identifier']}", headers=bearer(token)
    )
    return response.status_code


async def link(client, api, airline, token, ticket):
    return await client.post(
        f"{api}/airline/{airline['airline_identifier']}/link",
        json={"ticket": ticket},
        headers=bearer(token),
    )


async def apple_sign_in(client, api, apple_id):
    body = {"identity_token": identity_token(apple_id), "nonce": NONCE, "airline_name": "Apple"}
    response = await client.post(f"{api}/airline/create", json=body)
    assert response.status_code == 200, response.text
    return response.json()


async def add_aircraft(client, api, airline, token):
    response = await client.post(
        f"{api}/airline/{airline['airline_identifier']}/aircraft/create",
        json={"registration": "N1", "type": "SR22"},
        headers=bearer(token),
    )
    assert response.status_code == 200, response.text
    return response.json()


async def link_row(airline_id):
    async with engine.connect() as conn:
        return (
            await conn.execute(
                select(airline_users).where(airline_users.c.airline_id == airline_id)
            )
        ).first()


async def json_of(airline_id):
    async with engine.connect() as conn:
        return await conn.scalar(
            select(airlines.c.json_data).where(airlines.c.airline_id == airline_id)
        )


def apple_sub():
    return f"001234.{uuid.uuid4().hex}.0000"


# --- Sign-in -----------------------------------------------------------------------------


async def test_new_user_gets_a_new_airline_with_random_names(client, api, flyfun):
    user = await flyfun.add_user()
    airline = await sign_in(client, api, flyfun.ticket(user), airline_name="Fun Air")

    assert airline["airline_name"] == "Fun Air"
    assert airline["apple_identifier"] == ""
    assert airline["token"].startswith("ffb_")
    assert "key_name" not in airline
    assert re.fullmatch(r"[0-9a-f]{40}", airline["airline_identifier"])
    assert user.replace("-", "") not in airline["airline_identifier"]
    assert await get(client, api, airline, airline["token"]) == 200

    stored = await json_of(airline["airline_id"])
    assert "apple_identifier" not in stored
    key_name = stored["key_name"]
    assert re.fullmatch(r"ffb-[0-9a-f]{32}", key_name) and user not in key_name
    assert (await link_row(airline["airline_id"])).user_id == user

    # Its key files are named after key_name, and it can issue and verify tickets
    response = await client.get(
        f"{api}/airline/{airline['airline_identifier']}/keys", headers=bearer(airline["token"])
    )
    assert response.status_code == 200 and response.json()["baseName"] == key_name
    assert (settings.KEYS_PATH / f"{key_name}.pem").exists()

    headers = bearer(airline["token"])
    url = f"{api}/airline/{airline['airline_identifier']}"
    aircraft = (
        await client.post(
            f"{url}/aircraft/create", json={"registration": "N1", "type": "SR22"}, headers=headers
        )
    ).json()
    flight = (
        await client.post(
            f"{url}/flight/plan/{aircraft['aircraft_identifier']}", json=FLIGHT, headers=headers
        )
    ).json()
    passenger = (
        await client.post(
            f"{url}/passenger/create",
            json={"formattedName": "P", "apple_identifier": ""},
            headers=headers,
        )
    ).json()
    ticket = (
        await client.post(
            f"{url}/ticket/issue/{flight['flight_identifier']}/{passenger['passenger_identifier']}",
            json={"seatNumber": "1A"},
            headers=headers,
        )
    ).json()
    page = await client.get(f"/pages/yourBoardingPass/{ticket['ticket_identifier']}")
    assert page.status_code == 200

    # Deleting it removes its key files and its link
    assert (await client.delete(url, headers=headers)).status_code == 200
    assert not (settings.KEYS_PATH / f"{key_name}.pem").exists()
    assert await link_row(airline["airline_id"]) is None


async def test_same_user_gets_the_same_airline_and_a_new_token(client, api, flyfun):
    user = await flyfun.add_user()
    first = await sign_in(client, api, flyfun.ticket(user))
    assert first["airline_name"] == "My Airline"
    second = await sign_in(client, api, flyfun.ticket(user))
    assert second["airline_identifier"] == first["airline_identifier"]
    assert second["token"] != first["token"]
    assert await get(client, api, first, first["token"]) == 200  # the first one still works
    renamed = await sign_in(client, api, flyfun.ticket(user), airline_name="Renamed")
    assert renamed["airline_name"] == "Renamed"
    assert (await json_of(first["airline_id"]))["key_name"]  # renaming kept the key name


async def test_apple_user_finds_their_apple_airline(client, api, flyfun):
    sub = apple_sub()
    apple = await apple_sign_in(client, api, sub)
    await add_aircraft(client, api, apple, apple["token"])
    user = await flyfun.add_user(provider="apple", provider_sub=sub)

    airline = await sign_in(client, api, flyfun.ticket(user))
    assert airline["airline_identifier"] == apple["airline_identifier"]
    assert airline["apple_identifier"] == sub
    assert (await link_row(apple["airline_id"])).user_id == user
    # Linking doesn't end tokens already issued
    assert await get(client, api, apple, apple["token"]) == 200


async def test_apple_airline_linked_to_someone_else_is_not_taken(client, api, flyfun):
    sub = apple_sub()
    apple = await apple_sign_in(client, api, sub)
    first = await flyfun.add_user(provider="apple", provider_sub=sub)
    await sign_in(client, api, flyfun.ticket(first))
    second = await flyfun.add_user(provider="apple", provider_sub=sub)
    airline = await sign_in(client, api, flyfun.ticket(second))
    assert airline["airline_identifier"] != apple["airline_identifier"]


async def test_only_apple_accounts_match_apple_airlines(client, api, flyfun):
    sub = apple_sub()
    apple = await apple_sign_in(client, api, sub)
    user = await flyfun.add_user(provider="google", provider_sub=sub)
    airline = await sign_in(client, api, flyfun.ticket(user))
    assert airline["airline_identifier"] != apple["airline_identifier"]


async def test_two_sign_ins_at_the_same_moment_give_one_airline(client, api, flyfun):
    user = await flyfun.add_user()
    results = await asyncio.gather(*(sign_in(client, api, flyfun.ticket(user)) for _ in range(4)))
    assert len({airline["airline_identifier"] for airline in results}) == 1
    for airline in results:
        assert await get(client, api, airline, airline["token"]) == 200


async def test_new_airlines_are_limited(client, api, flyfun, monkeypatch):
    from app.core import limits

    monkeypatch.setattr(limits, "new_verified_airlines", limits.RateLimiter(1, DAY))
    await sign_in(client, api, flyfun.ticket(await flyfun.add_user()))
    await sign_in(client, api, flyfun.ticket(await flyfun.add_user()), expect=429)


# --- Refusals ----------------------------------------------------------------------------


async def test_off_by_default(client, api, monkeypatch):
    assert Settings(_env_file=None).FLYFUN_SIGNIN is False
    monkeypatch.setattr(settings, "FLYFUN_SIGNIN", False)
    response = await client.post(f"{api}/airline/flyfun", json={"ticket": "x" * 40})
    assert response.status_code == 404


async def test_link_is_off_too(client, api, flyfun, monkeypatch):
    airline = await sign_in(client, api, flyfun.ticket(await flyfun.add_user()))
    monkeypatch.setattr(settings, "FLYFUN_SIGNIN", False)
    response = await link(client, api, airline, airline["token"], "x" * 40)
    assert response.status_code == 404


@pytest.mark.parametrize(
    "make",
    [
        lambda fake, user: "fake.unknown-ticket-" + secrets.token_hex(8),
        lambda fake, user: fake.ticket(user, age=61),
        lambda fake, user: fake.ticket(user, app="forms"),
    ],
    ids=["unknown", "expired", "other app"],
)
async def test_bad_tickets_are_401(client, api, flyfun, make):
    user = await flyfun.add_user()
    response = await client.post(f"{api}/airline/flyfun", json={"ticket": make(flyfun, user)})
    assert response.status_code == 401
    assert response.json()["detail"] == "Invalid ticket"


async def test_a_ticket_works_once(client, api, flyfun):
    ticket = flyfun.ticket(await flyfun.add_user())
    await sign_in(client, api, ticket)
    await sign_in(client, api, ticket, expect=401)


async def test_junk_is_refused_without_asking_flyfun(client, api, flyfun):
    for junk in ("short", "has spaces in it, sixteen+", "<script>alert(1)</script>xxxxxx"):
        response = await client.post(f"{api}/airline/flyfun", json={"ticket": junk})
        assert response.status_code == 401
    assert flyfun.redeem_calls == 0
    response = await client.post(f"{api}/airline/flyfun", json={"ticket": "x" * 2049})
    assert response.status_code == 422


async def test_unapproved_or_signed_out_users_get_no_ticket_redeemed(client, api, flyfun):
    user = await flyfun.add_user(approved=False)
    await sign_in(client, api, flyfun.ticket(user), expect=401)
    user = await flyfun.add_user()
    ticket = flyfun.ticket(user)
    await flyfun.log_out_everywhere(user)
    await sign_in(client, api, ticket, expect=401)


@pytest.mark.parametrize("answer", [404, 422, 429, 500, 502, 302])
async def test_flyfun_trouble_is_503_not_401(client, api, flyfun, answer):
    flyfun.answer = answer
    await sign_in(client, api, flyfun.ticket(await flyfun.add_user()), expect=503)


async def test_flyfun_unreachable_is_503(client, api, flyfun):
    flyfun.down = True
    await sign_in(client, api, flyfun.ticket(await flyfun.add_user()), expect=503)


@pytest.mark.parametrize(
    "body",
    [
        {},
        {"user_id": 5, "provider": "email"},
        {"user_id": "", "provider": "email"},
        ["x"],
        {"user_id": "u" * 65, "provider": "x"},
    ],
)
async def test_an_odd_answer_is_503(client, api, flyfun, body):
    flyfun.body = body
    await sign_in(client, api, flyfun.ticket(await flyfun.add_user()), expect=503)


async def test_an_odd_apple_id_matches_nothing(client, api, flyfun):
    user = await flyfun.add_user(provider="apple", provider_sub="../../etc/passwd")
    airline = await sign_in(client, api, flyfun.ticket(user))
    assert airline["apple_identifier"] == ""


async def test_refused_tickets_per_caller_are_limited(client, api, flyfun):
    for _ in range(3):
        await sign_in(client, api, "fake.unknown-" + secrets.token_hex(8), expect=401)
    calls = flyfun.redeem_calls
    await sign_in(client, api, flyfun.ticket(await flyfun.add_user()), expect=429)
    assert flyfun.redeem_calls == calls  # FlyFun's own limit isn't spent


async def test_tries_per_caller_are_limited(client, api, flyfun):
    for _ in range(10):
        await sign_in(client, api, flyfun.ticket(await flyfun.add_user()))
    await sign_in(client, api, flyfun.ticket(await flyfun.add_user()), expect=429)


async def test_key_names_of_flyfun_airlines_cant_be_taken_by_an_apple_id(client, api, flyfun):
    airline = await sign_in(client, api, flyfun.ticket(await flyfun.add_user()))
    key_name = (await json_of(airline["airline_id"]))["key_name"]
    response = await client.post(
        f"{api}/airline/create", json={"apple_identifier": key_name, "airline_name": "X"}
    )
    assert response.status_code == 422
    user = await flyfun.add_user(provider="apple", provider_sub=key_name)
    other = await sign_in(client, api, flyfun.ticket(user))
    assert other["apple_identifier"] == "" and other["airline_id"] != airline["airline_id"]


async def test_the_ticket_is_never_taken_from_the_url(client, api, flyfun):
    ticket = flyfun.ticket(await flyfun.add_user())
    response = await client.post(f"{api}/airline/flyfun?ticket={ticket}", json={})
    assert response.status_code == 422
    assert flyfun.redeem_calls == 0


# --- Linking -----------------------------------------------------------------------------


async def test_email_user_links_their_apple_airline(client, api, flyfun):
    apple = await apple_sign_in(client, api, apple_sub())
    user = await flyfun.add_user(provider="email")
    response = await link(client, api, apple, apple["token"], flyfun.ticket(user))
    assert response.status_code == 200, response.text
    assert response.json()["airline_identifier"] == apple["airline_identifier"]
    assert await get(client, api, apple, apple["token"]) == 200

    airline = await sign_in(client, api, flyfun.ticket(user))
    assert airline["airline_identifier"] == apple["airline_identifier"]
    # Linking again to the same user changes nothing
    assert (await link(client, api, apple, apple["token"], flyfun.ticket(user))).status_code == 200


async def test_link_refuses_the_old_apple_id_bearer(client, api, flyfun):
    apple_id = f"test.{uuid.uuid4().hex}"
    response = await client.post(
        f"{api}/airline/create", json={"apple_identifier": apple_id, "airline_name": "Old"}
    )
    airline = response.json()
    ticket = flyfun.ticket(await flyfun.add_user())
    response = await link(client, api, airline, apple_id, ticket)
    assert response.status_code == 401
    assert flyfun.redeem_calls == 0
    assert await link_row(airline["airline_id"]) is None


async def test_link_refuses_an_airline_linked_elsewhere(client, api, flyfun):
    owner = await flyfun.add_user()
    airline = await sign_in(client, api, flyfun.ticket(owner))
    other = await flyfun.add_user()
    response = await link(client, api, airline, airline["token"], flyfun.ticket(other))
    assert response.status_code == 409
    assert (await link_row(airline["airline_id"])).user_id == owner


async def test_link_refuses_a_user_with_an_airline_in_use(client, api, flyfun):
    user = await flyfun.add_user()
    own = await sign_in(client, api, flyfun.ticket(user))
    await add_aircraft(client, api, own, own["token"])
    apple = await apple_sign_in(client, api, apple_sub())
    response = await link(client, api, apple, apple["token"], flyfun.ticket(user))
    assert response.status_code == 409
    assert await link_row(apple["airline_id"]) is None
    assert (await link_row(own["airline_id"])).user_id == user


async def test_link_replaces_a_brand_new_empty_airline(client, api, flyfun):
    user = await flyfun.add_user()
    own = await sign_in(client, api, flyfun.ticket(user))
    await client.get(
        f"{api}/airline/{own['airline_identifier']}/keys", headers=bearer(own["token"])
    )
    key_name = (await json_of(own["airline_id"]))["key_name"]
    assert (settings.KEYS_PATH / f"{key_name}.pem").exists()

    apple = await apple_sign_in(client, api, apple_sub())
    response = await link(client, api, apple, apple["token"], flyfun.ticket(user))
    assert response.status_code == 200, response.text
    assert (await link_row(apple["airline_id"])).user_id == user
    assert await json_of(own["airline_id"]) is None
    assert not (settings.KEYS_PATH / f"{key_name}.pem").exists()
    assert await get(client, api, own, own["token"]) == 404


async def test_user_a_cannot_reach_or_link_user_b(client, api, flyfun):
    a, b = await flyfun.add_user(), await flyfun.add_user()
    airline_a = await sign_in(client, api, flyfun.ticket(a))
    airline_b = await sign_in(client, api, flyfun.ticket(b))
    assert await get(client, api, airline_b, airline_a["token"]) == 401
    # A's token on B's link route; B's token with A's ticket; A's token with B's ticket
    assert (
        await link(client, api, airline_b, airline_a["token"], flyfun.ticket(a))
    ).status_code == 401
    assert (
        await link(client, api, airline_b, airline_b["token"], flyfun.ticket(a))
    ).status_code == 409
    assert (
        await link(client, api, airline_a, airline_a["token"], flyfun.ticket(b))
    ).status_code == 409
    assert (await link_row(airline_a["airline_id"])).user_id == a
    assert (await link_row(airline_b["airline_id"])).user_id == b


# --- Ending access -----------------------------------------------------------------------


async def test_deleted_or_unapproved_user_loses_access(client, api, flyfun):
    user = await flyfun.add_user()
    airline = await sign_in(client, api, flyfun.ticket(user))
    await flyfun.set_user(user, approved=False)
    assert await get(client, api, airline, airline["token"]) == 401
    await flyfun.set_user(user, approved=True)
    assert await get(client, api, airline, airline["token"]) == 200
    await flyfun.delete_user(user)
    assert await get(client, api, airline, airline["token"]) == 401


async def test_log_out_everywhere_ends_older_tokens(client, api, flyfun):
    user = await flyfun.add_user()
    airline = await sign_in(client, api, flyfun.ticket(user))
    apple_token_check = await get(client, api, airline, airline["token"])
    assert apple_token_check == 200
    await flyfun.log_out_everywhere(user)
    assert await get(client, api, airline, airline["token"]) == 401
    await asyncio.sleep(1.1)  # tickets from the next second on are fine
    again = await sign_in(client, api, flyfun.ticket(user))
    assert await get(client, api, again, again["token"]) == 200


async def test_log_out_everywhere_also_ends_apple_tokens_of_a_linked_airline(client, api, flyfun):
    sub = apple_sub()
    apple = await apple_sign_in(client, api, sub)
    user = await flyfun.add_user(provider="apple", provider_sub=sub)
    await sign_in(client, api, flyfun.ticket(user))
    await flyfun.log_out_everywhere(user)
    assert await get(client, api, apple, apple["token"]) == 401


async def test_linked_tokens_expire_after_90_days(client, api, flyfun):
    user = await flyfun.add_user()
    airline = await sign_in(client, api, flyfun.ticket(user))
    async with engine.begin() as conn:
        await conn.execute(
            text(
                "UPDATE AirlineTokens SET created = NOW() - INTERVAL 91 DAY WHERE airline_id = :a"
            ),
            {"a": airline["airline_id"]},
        )
        await conn.execute(
            text("UPDATE AirlineUsers SET created = NOW() - INTERVAL 91 DAY WHERE airline_id = :a"),
            {"a": airline["airline_id"]},
        )
    assert await get(client, api, airline, airline["token"]) == 401


async def test_an_old_token_gets_90_days_from_the_link(client, api, flyfun):
    sub = apple_sub()
    apple = await apple_sign_in(client, api, sub)
    async with engine.begin() as conn:
        await conn.execute(
            text(
                "UPDATE AirlineTokens SET created = NOW() - INTERVAL 200 DAY WHERE airline_id = :a"
            ),
            {"a": apple["airline_id"]},
        )
    user = await flyfun.add_user(provider="apple", provider_sub=sub)
    await sign_in(client, api, flyfun.ticket(user))
    assert await get(client, api, apple, apple["token"]) == 200


async def test_unlinked_apple_tokens_dont_expire(client, api, flyfun):
    apple = await apple_sign_in(client, api, apple_sub())
    async with engine.begin() as conn:
        await conn.execute(
            text(
                "UPDATE AirlineTokens SET created = NOW() - INTERVAL 400 DAY WHERE airline_id = :a"
            ),
            {"a": apple["airline_id"]},
        )
    assert await get(client, api, apple, apple["token"]) == 200


async def test_users_unreadable_is_503(client, api, flyfun, monkeypatch):
    airline = await sign_in(client, api, flyfun.ticket(await flyfun.add_user()))
    monkeypatch.setattr(settings, "FLYFUN_DB_PASSWORD", "wrong-" + secrets.token_hex(4))
    monkeypatch.setattr(settings, "FLYFUN_DB_NAME", "no_such_db")
    await flyfun_users.dispose()
    assert await get(client, api, airline, airline["token"]) == 503


async def test_users_too_slow_is_503(client, api, flyfun, monkeypatch):
    airline = await sign_in(client, api, flyfun.ticket(await flyfun.add_user()))
    assert await get(client, api, airline, airline["token"]) == 200
    # 0: wait_for gives up before the query has run, as a hung query would after 3 s
    monkeypatch.setattr(flyfun_users, "QUERY_TIMEOUT_S", 0)
    assert await get(client, api, airline, airline["token"]) == 503


async def test_users_not_configured(client, api, flyfun, monkeypatch):
    airline = await sign_in(client, api, flyfun.ticket(await flyfun.add_user()))
    monkeypatch.setattr(settings, "FLYFUN_DB_HOST", "")
    assert await get(client, api, airline, airline["token"]) == 503
    monkeypatch.setattr(settings, "DEBUG", True)
    assert await get(client, api, airline, airline["token"]) == 200


def test_production_refuses_to_start_without_the_users_check():
    on = {"FLYFUN_SIGNIN": True, "_env_file": None}
    assert Settings(**on).flyfun_problems()
    assert not Settings(**on, DEBUG=True).flyfun_problems()
    assert not Settings(_env_file=None).flyfun_problems()  # off
    configured = {**on, "FLYFUN_DB_HOST": "h", "FLYFUN_DB_USER": "u", "FLYFUN_DB_NAME": "n"}
    assert not Settings(**configured).flyfun_problems()
    assert Settings(**configured, FLYFUN_URL="http://flyfun.example.invalid").flyfun_problems()


async def test_the_three_column_grant_is_enough(client, flyfun, monkeypatch):
    """A MySQL user that may read users.id, approved and tokens_valid_after only."""
    name, password = f"ffbtest{secrets.token_hex(4)}", secrets.token_hex(16)
    database = settings.DB_NAME
    async with engine.begin() as conn:
        await conn.execute(text(f"CREATE USER '{name}'@'%' IDENTIFIED BY '{password}'"))
        await conn.execute(
            text(
                "GRANT SELECT (id, approved, tokens_valid_after)"
                f" ON `{database}`.users TO '{name}'@'%'"
            )
        )
    try:
        user = await flyfun.add_user()
        monkeypatch.setattr(settings, "FLYFUN_DB_USER", name)
        monkeypatch.setattr(settings, "FLYFUN_DB_PASSWORD", password)
        await flyfun_users.dispose()
        state = await flyfun_users.user_state(user)
        assert state is not None and state.approved
        total, found = await flyfun_users.existing_ids([user, "missing"])
        assert total >= 1 and found == {user}
        # and nothing more: the email column is out of reach
        bad = settings.get_flyfun_users_url()
        from sqlalchemy.ext.asyncio import create_async_engine
        from sqlalchemy.pool import NullPool

        limited = create_async_engine(bad, poolclass=NullPool)
        with pytest.raises(DBAPIError):
            async with limited.connect() as conn:
                await conn.execute(text("SELECT email FROM users LIMIT 1"))
        await limited.dispose()
    finally:
        await flyfun_users.dispose()
        async with engine.begin() as conn:
            await conn.execute(text(f"DROP USER '{name}'@'%'"))


# --- Cleanup of deleted FlyFun users -----------------------------------------------------


@pytest.fixture
async def only_these_links(flyfun):
    """The cleanup looks at every link: start without those of other tests."""
    async with engine.begin() as conn:
        await conn.execute(airline_users.delete())
    yield


async def cleanup(now=None):
    async with AsyncSessionLocal() as db:
        return await airline_link.delete_orphans(db, now)


async def cleanup_twice():
    """Two daily runs: a missing user is only deleted when the second one confirms it."""
    now = time.time()
    first = await cleanup(now)
    assert first == 0
    return await cleanup(now + airline_link.CONFIRM_AFTER)


async def test_cleanup_deletes_airlines_of_deleted_users(client, api, flyfun, only_these_links):
    kept_user, gone_user = await flyfun.add_user(), await flyfun.add_user()
    kept = await sign_in(client, api, flyfun.ticket(kept_user))
    gone = await sign_in(client, api, flyfun.ticket(gone_user))
    for _ in range(4):  # enough links that one going isn't "too many"
        await sign_in(client, api, flyfun.ticket(await flyfun.add_user()))
    await client.get(
        f"{api}/airline/{gone['airline_identifier']}/keys", headers=bearer(gone["token"])
    )
    key_name = (await json_of(gone["airline_id"]))["key_name"]
    await flyfun.delete_user(gone_user)

    assert await cleanup() == 0  # first seen missing
    assert await json_of(gone["airline_id"]) is not None
    assert await cleanup(time.time() + airline_link.CONFIRM_AFTER) == 1
    assert await json_of(gone["airline_id"]) is None
    assert not (settings.KEYS_PATH / f"{key_name}.pem").exists()
    assert await json_of(kept["airline_id"]) is not None


async def test_cleanup_keeps_unapproved_users(client, api, flyfun, only_these_links):
    user = await flyfun.add_user()
    airline = await sign_in(client, api, flyfun.ticket(user))
    await flyfun.set_user(user, approved=False)
    assert await cleanup_twice() == 0
    assert await json_of(airline["airline_id"]) is not None


async def test_cleanup_deletes_nothing_if_users_look_empty(
    client, api, flyfun, only_these_links, monkeypatch
):
    airline = await sign_in(client, api, flyfun.ticket(await flyfun.add_user()))

    async def empty(ids):
        return 0, set()

    monkeypatch.setattr(flyfun_users, "existing_ids", empty)
    assert await cleanup_twice() == 0
    assert await json_of(airline["airline_id"]) is not None


async def test_cleanup_deletes_nothing_if_users_too_slow(
    client, api, flyfun, only_these_links, monkeypatch
):
    user = await flyfun.add_user()
    airline = await sign_in(client, api, flyfun.ticket(user))
    await flyfun.delete_user(user)  # would go, if the users could be read in time
    monkeypatch.setattr(flyfun_users, "CLEANUP_TIMEOUT_S", 0)
    assert await cleanup_twice() == 0
    assert await json_of(airline["airline_id"]) is not None


async def test_cleanup_deletes_nothing_if_users_unreadable(
    client, api, flyfun, only_these_links, monkeypatch
):
    airline = await sign_in(client, api, flyfun.ticket(await flyfun.add_user()))
    monkeypatch.setattr(settings, "FLYFUN_DB_NAME", "no_such_db")
    await flyfun_users.dispose()
    assert await cleanup_twice() == 0
    assert await json_of(airline["airline_id"]) is not None


async def test_cleanup_deletes_nothing_if_too_many_would_go(client, api, flyfun, only_these_links):
    users = [await flyfun.add_user() for _ in range(5)]
    airlines_ = [await sign_in(client, api, flyfun.ticket(user)) for user in users]
    for user in users[:4]:
        await flyfun.delete_user(user)
    assert await cleanup_twice() == 0
    for airline in airlines_:
        assert await json_of(airline["airline_id"]) is not None


async def test_cleanup_deletes_nothing_if_none_of_our_users_is_there(
    client, api, flyfun, only_these_links
):
    users = [await flyfun.add_user() for _ in range(4)]
    airlines_ = [await sign_in(client, api, flyfun.ticket(user)) for user in users]
    await flyfun.add_user()  # the table isn't empty, but holds none of ours
    for user in users:
        await flyfun.delete_user(user)
    assert await cleanup_twice() == 0
    for airline in airlines_:
        assert await json_of(airline["airline_id"]) is not None


async def test_cleanup_forgets_a_user_who_comes_back(client, api, flyfun, only_these_links):
    users = [await flyfun.add_user() for _ in range(4)]
    airlines_ = [await sign_in(client, api, flyfun.ticket(user)) for user in users]
    now = time.time()
    async with engine.begin() as conn:
        await conn.execute(
            text("UPDATE users SET id = CONCAT(id, 'x') WHERE id = :id"), {"id": users[0]}
        )
    assert await cleanup(now) == 0
    async with engine.begin() as conn:
        await conn.execute(
            text("UPDATE users SET id = :id WHERE id = CONCAT(:id, 'x')"), {"id": users[0]}
        )
    assert await cleanup(now + 1) == 0
    assert await cleanup(now + airline_link.CONFIRM_AFTER) == 0
    assert await json_of(airlines_[0]["airline_id"]) is not None


# --- Logs --------------------------------------------------------------------------------


async def test_no_ticket_or_apple_id_in_the_logs(client, api, flyfun, caplog):
    caplog.set_level(logging.DEBUG)
    sub = apple_sub()
    user = await flyfun.add_user(provider="apple", provider_sub=sub)
    tickets = [flyfun.ticket(user) for _ in range(3)]
    await sign_in(client, api, tickets[0])
    await sign_in(client, api, tickets[0], expect=401)
    flyfun.answer = 500
    await sign_in(client, api, tickets[1], expect=503)
    flyfun.answer, flyfun.down = None, True
    await sign_in(client, api, tickets[2], expect=503)
    log = "\n".join(caplog.handler.format(record) for record in caplog.records)
    assert "redeem" in log  # the log was captured
    for secret in (*tickets, sub, user):
        assert secret not in log
