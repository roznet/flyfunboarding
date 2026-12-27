"""Key file names come from the caller: they must stay inside KEYS_PATH, private keys at mode 600."""
import os
import stat

import pytest
from httpx import AsyncClient

from app.config import settings
from app.services.signature_service import SignatureService

BAD_NAMES = [
    "", ".", "..", "../evil", "../certs/certificate", "/tmp/evil", "a/b", "a\\b",
    ".hidden", "a\x00b", "good\n", "a b", "x" * 129,
]
GOOD_NAMES = [
    "001234.0123456789abcdef0123456789abcdef.1234",  # Sign in with Apple
    "0a2eb12d-f13d-4c29-ab62-4fb3de3d9982",
    "test.apple.id.123",
]


@pytest.fixture
def keys_dir(tmp_path, monkeypatch):
    path = tmp_path / "keys"
    monkeypatch.setattr(settings, "KEYS_PATH", path)
    return path


def mode(path) -> int:
    return stat.S_IMODE(path.stat().st_mode)


@pytest.mark.parametrize("name", BAD_NAMES)
def test_unsafe_name_never_touches_disk(keys_dir, name):
    with pytest.raises(ValueError):
        SignatureService.retrieve_or_create(name)
    with pytest.raises(ValueError):
        SignatureService.create(name)
    assert list(keys_dir.parent.rglob("*")) == []


def test_unsafe_name_does_not_load_keys_outside(keys_dir):
    SignatureService.create("outside")
    for ext in ("pem", "pub"):
        (keys_dir / f"outside.{ext}").rename(keys_dir.parent / f"outside.{ext}")
    service = SignatureService("../outside")
    assert not service.can_sign() and not service.can_verify()


@pytest.mark.parametrize("name", GOOD_NAMES)
def test_good_name_creates_then_reuses_keys(keys_dir, name):
    first = SignatureService.retrieve_or_create(name)
    assert first.can_sign() and first.can_verify()
    again = SignatureService.retrieve_or_create(name)
    assert again.export_public_keys() == first.export_public_keys()


def test_private_key_mode_is_600(keys_dir):
    old = os.umask(0o022)
    try:
        SignatureService.create("new")
        # an existing, more open file is tightened too
        (keys_dir / "old.pem").write_bytes(b"")
        (keys_dir / "old.pem").chmod(0o644)
        SignatureService.create("old")
    finally:
        os.umask(old)
    assert mode(keys_dir / "new.pem") == 0o600
    assert mode(keys_dir / "old.pem") == 0o600


@pytest.mark.asyncio
@pytest.mark.parametrize("name", BAD_NAMES)
async def test_create_airline_rejects_unsafe_identifier(client: AsyncClient, api: str, name):
    response = await client.post(
        f"{api}/airline/create", json={"apple_identifier": name, "airline_name": "Bad"}
    )
    assert response.status_code == 422
