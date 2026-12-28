"""Verified Sign in with Apple, server-issued tokens and the end of Apple ids as passwords."""
import hashlib
import time
import uuid
from datetime import date, timedelta

import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import rsa

from app.config import Settings, settings
from app.database.connection import engine
from app.database.tables import airline_tokens
from app.services import apple_identity
from app.services.signature_service import SignatureService

NONCE = "a-raw-nonce-of-the-app"
KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)
OTHER_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)


@pytest.fixture(autouse=True)
def setup(monkeypatch, tmp_path):
    monkeypatch.setattr(apple_identity, "_signing_key", lambda token: KEY.public_key())
    monkeypatch.setattr(settings, "APPLE_APP_IDS", "net.ro-z.flyfunboarding")
    monkeypatch.setattr(settings, "LEGACY_AUTH_UNTIL", None)
    monkeypatch.setattr(settings, "KEYS_PATH", tmp_path / "keys")


@pytest.fixture
def apple_id() -> str:
    return f"001234.{uuid.uuid4().hex}.0000"


def identity_token(sub, key=KEY, algorithm="RS256", drop=(), **changes) -> str:
    now = int(time.time())
    claims = {
        "iss": "https://appleid.apple.com",
        "aud": "net.ro-z.flyfunboarding",
        "sub": sub,
        "iat": now,
        "exp": now + 600,
        "nonce": hashlib.sha256(NONCE.encode()).hexdigest(),
        **changes,
    }
    return jwt.encode({k: v for k, v in claims.items() if k not in drop}, key, algorithm=algorithm)


def bearer(token) -> dict:
    return {"Authorization": f"Bearer {token}"}


async def sign_in(client, api, apple_id, **extra):
    body = {"identity_token": identity_token(apple_id), "nonce": NONCE, **extra}
    response = await client.post(f"{api}/airline/create", json=body)
    assert response.status_code == 200, response.text
    return response.json()


async def legacy_sign_in(client, api, apple_id, name="Legacy"):
    return await client.post(
        f"{api}/airline/create", json={"apple_identifier": apple_id, "airline_name": name}
    )


async def get(client, api, airline, token):
    response = await client.get(
        f"{api}/airline/{airline['airline_identifier']}", headers=bearer(token)
    )
    return response.status_code


async def test_sign_in_issues_a_working_token_stored_hashed(client, api, apple_id):
    airline = await sign_in(client, api, apple_id, airline_name="Verified")
    assert airline["apple_identifier"] == apple_id
    assert airline["airline_name"] == "Verified"
    assert await get(client, api, airline, airline["token"]) == 200

    async with engine.connect() as conn:
        rows = (await conn.execute(
            airline_tokens.select().where(airline_tokens.c.airline_id == airline["airline_id"])
        )).fetchall()
    assert [r.token_hash for r in rows] == [hashlib.sha256(airline["token"].encode()).hexdigest()]


async def test_apple_id_comes_from_the_token_not_the_body(client, api, apple_id):
    victim = f"001234.{uuid.uuid4().hex}.0000"
    airline = await sign_in(client, api, apple_id, apple_identifier=victim)
    assert airline["apple_identifier"] == apple_id


@pytest.mark.parametrize("make", [
    lambda s: identity_token(s, key=OTHER_KEY),
    lambda s: identity_token(s, aud="com.example.other"),
    lambda s: identity_token(s, iss="https://example.com"),
    lambda s: identity_token(s, exp=int(time.time()) - 10),
    lambda s: identity_token(s, nonce="wrong"),
    lambda s: identity_token(s, drop=("nonce",)),
    lambda s: identity_token(s, drop=("exp",)),
    lambda s: identity_token(s, key="k" * 32, algorithm="HS256"),
    lambda s: identity_token(s, key=None, algorithm="none"),
    lambda s: identity_token("../evil"),
    lambda s: "not-a-token",
], ids=["key", "aud", "iss", "expired", "nonce", "no-nonce", "no-exp", "hs256", "none", "sub", "junk"])
async def test_bad_identity_token_is_refused(client, api, apple_id, make):
    response = await client.post(
        f"{api}/airline/create", json={"identity_token": make(apple_id), "nonce": NONCE}
    )
    assert response.status_code == 401


async def test_nonce_is_required_and_input_is_not_echoed(client, api, apple_id):
    token = identity_token(apple_id)
    response = await client.post(f"{api}/airline/create", json={"identity_token": token})
    assert response.status_code == 422
    assert token not in response.text
    assert (await client.post(f"{api}/airline/create", json={})).status_code == 422


async def test_apple_keys_unreachable_is_503(client, api, apple_id, monkeypatch):
    def fail(token):
        raise jwt.PyJWKClientConnectionError("down")
    monkeypatch.setattr(apple_identity, "_signing_key", fail)
    response = await client.post(
        f"{api}/airline/create", json={"identity_token": "x", "nonce": NONCE}
    )
    assert response.status_code == 503


async def test_upgrade_keeps_the_airline_and_ends_legacy_access(client, api, apple_id):
    old = (await legacy_sign_in(client, api, apple_id)).json()
    assert old.get("token") is None
    assert await get(client, api, old, apple_id) == 200

    new = await sign_in(client, api, apple_id)
    assert new["airline_id"] == old["airline_id"]
    assert new["airline_name"] == "Legacy"  # no name sent: kept
    assert await get(client, api, new, new["token"]) == 200

    # the Apple id is no longer a password, neither as Bearer nor to sign in
    assert await get(client, api, old, apple_id) == 401
    assert (await legacy_sign_in(client, api, apple_id, "Hijacked")).status_code == 403

    # still so once the only token is revoked
    response = await client.delete(
        f"{api}/airline/{new['airline_identifier']}/token", headers=bearer(new["token"])
    )
    assert response.status_code == 200
    assert await get(client, api, new, new["token"]) == 401
    assert await get(client, api, old, apple_id) == 401


async def test_token_only_works_for_its_airline(client, api, apple_id):
    mine = await sign_in(client, api, apple_id)
    other = await sign_in(client, api, f"001234.{uuid.uuid4().hex}.0000")
    assert await get(client, api, other, mine["token"]) == 401


async def test_sign_out_leaves_other_devices(client, api, apple_id):
    phone, ipad = [await sign_in(client, api, apple_id) for _ in range(2)]
    await client.delete(
        f"{api}/airline/{phone['airline_identifier']}/token", headers=bearer(phone["token"])
    )
    assert await get(client, api, phone, phone["token"]) == 401
    assert await get(client, api, ipad, ipad["token"]) == 200


async def test_legacy_cutoff(client, api, apple_id, monkeypatch):
    old = (await legacy_sign_in(client, api, apple_id)).json()
    today = settings_today()
    monkeypatch.setattr(settings, "LEGACY_AUTH_UNTIL", today)
    assert await get(client, api, old, apple_id) == 200
    monkeypatch.setattr(settings, "LEGACY_AUTH_UNTIL", today - timedelta(days=1))
    assert await get(client, api, old, apple_id) == 401
    assert (await legacy_sign_in(client, api, apple_id)).status_code == 403
    new = await sign_in(client, api, apple_id)
    assert await get(client, api, new, new["token"]) == 200


def settings_today() -> date:
    from datetime import datetime, timezone
    return datetime.now(timezone.utc).date()


def test_empty_cutoff_means_none(monkeypatch):
    monkeypatch.setenv("LEGACY_AUTH_UNTIL", "")
    assert Settings().LEGACY_AUTH_UNTIL is None
    monkeypatch.setenv("LEGACY_AUTH_UNTIL", "2027-03-31")
    assert Settings().LEGACY_AUTH_UNTIL == date(2027, 3, 31)


async def test_rename(client, api, apple_id):
    airline = await sign_in(client, api, apple_id, airline_name="Before")
    url = f"{api}/airline/{airline['airline_identifier']}"
    response = await client.post(url, json={"airline_name": "After"}, headers=bearer(airline["token"]))
    assert response.status_code == 200
    assert response.json()["airline_name"] == "After"
    assert (await client.post(url, json={"airline_name": "X"})).status_code == 401
    got = (await client.get(url, headers=bearer(airline["token"]))).json()
    assert (got["airline_name"], got["apple_identifier"]) == ("After", apple_id)


async def test_delete_removes_tokens_and_key_files(client, api, apple_id):
    airline = await sign_in(client, api, apple_id)
    url = f"{api}/airline/{airline['airline_identifier']}"
    await client.get(f"{url}/keys", headers=bearer(airline["token"]))
    assert len(list(settings.KEYS_PATH.iterdir())) == 2

    assert (await client.delete(url, headers=bearer(airline["token"]))).status_code == 200
    assert list(settings.KEYS_PATH.iterdir()) == []
    assert await get(client, api, airline, airline["token"]) == 404
    async with engine.connect() as conn:
        rows = await conn.execute(
            airline_tokens.select().where(airline_tokens.c.airline_id == airline["airline_id"])
        )
        assert rows.fetchall() == []


def test_delete_keys_stays_inside_keys_path(tmp_path):
    SignatureService.create("inside")
    outside = tmp_path / "outside.pem"
    outside.write_text("x")
    SignatureService.delete_keys("../outside")
    assert outside.exists()


async def test_new_airline_without_a_name_gets_the_default(client, api, apple_id):
    assert (await sign_in(client, api, apple_id))["airline_name"] == "My Airline"
    await sign_in(client, api, apple_id, airline_name="Mine")
    assert (await sign_in(client, api, apple_id))["airline_name"] == "Mine"
