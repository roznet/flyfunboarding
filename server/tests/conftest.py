"""
Pytest configuration and fixtures for async tests.

This file ensures proper event loop and database connection management.
"""
import pytest
from typing import AsyncGenerator

from httpx import AsyncClient, ASGITransport

from app.core import limits
from app.database.connection import engine
from app.database.tables import airline_tokens
from app.main import app, API


@pytest.fixture(autouse=True)
def no_leftover_rate_limits():
    """All tests call from the same address."""
    limits.new_unverified_airlines._events.clear()
    limits.new_verified_airlines._events.clear()


@pytest.fixture(scope="session")
async def client() -> AsyncGenerator[AsyncClient, None]:
    """
    Create an async HTTP client for testing.

    Session-scoped to share the same client (and event loop) across all tests.
    This prevents the "attached to a different loop" errors.
    """
    # ASGITransport doesn't run the lifespan, which creates this table
    async with engine.begin() as conn:
        await conn.run_sync(airline_tokens.create, checkfirst=True)

    async with AsyncClient(
        transport=ASGITransport(app=app),
        base_url="http://test"
    ) as ac:
        yield ac


@pytest.fixture(scope="session")
def api() -> str:
    """API route prefix (e.g. /api/v1) from app config."""
    return API
