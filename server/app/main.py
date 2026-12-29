"""
Fly Fun Boarding API - FastAPI Application Entry Point
"""
import asyncio
import logging
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI
from fastapi.staticfiles import StaticFiles

from app.config import settings
from app.database.connection import AsyncSessionLocal, engine
from app.database.tables import airline_tokens, airline_users
from app.services import airline_link, flyfun_users
from app.core.exceptions import register_exception_handlers
from app.core.limits import BodySizeLimitMiddleware
from app.core.security import (
    RedactedErrorMiddleware,
    SecurityHeadersMiddleware,
    install_access_log_filter,
)
from sqlalchemy import text

# API route prefix from config (e.g. /api/v1)
API = settings.api_prefix


@asynccontextmanager
async def lifespan(app: FastAPI):
    """Application lifespan - startup and shutdown events."""
    # Startup: refuse to run without secrets (e.g. .env.secrets missing or not installed).
    # An empty SECRET would also make system auth accept "Bearer " with no token.
    missing = settings.missing_secrets()
    if missing:
        raise RuntimeError(
            f"Required secrets are empty: {', '.join(missing)}. They come from "
            "server/.env.secrets (docker compose passes it via env_file)."
        )
    problems = settings.flyfun_problems()
    if problems:
        raise RuntimeError("FlyFun sign-in is misconfigured: " + "; ".join(problems))
    # Startup: verify database connection
    async with engine.begin() as conn:
        await conn.execute(text("SELECT 1"))
        # The tables added since the PHP schema
        await conn.run_sync(airline_tokens.create, checkfirst=True)
        await conn.run_sync(airline_users.create, checkfirst=True)
    # Airlines of deleted FlyFun users go at startup and daily, whenever their users can be read
    cleanup = None
    if flyfun_users.configured():
        cleanup = asyncio.create_task(airline_link.run_cleanup_daily(AsyncSessionLocal))
    elif settings.FLYFUN_SIGNIN:
        logging.getLogger(__name__).warning("FLYFUN_DB_* not set: FlyFun users not checked")
    yield
    # Shutdown: dispose engine
    if cleanup is not None:
        cleanup.cancel()
    await flyfun_users.dispose()
    await engine.dispose()


app = FastAPI(
    title="Fly Fun Boarding API",
    version="1.0.0",
    description="API for Fly Fun Boarding app",
    lifespan=lifespan,
    # Interactive docs only while developing
    docs_url="/docs" if settings.DEBUG else None,
    redoc_url="/redoc" if settings.DEBUG else None,
    openapi_url="/openapi.json" if settings.DEBUG else None,
)

# Innermost first (add_middleware wraps outward): the body limit next to the routes, then the
# error middleware, so it catches what the routes raise before Starlette logs it, and the
# headers outermost, so the 413 and 500 get them too.
app.add_middleware(BodySizeLimitMiddleware)
app.add_middleware(RedactedErrorMiddleware)
app.add_middleware(SecurityHeadersMiddleware)
install_access_log_filter()

# Register custom exception handlers
register_exception_handlers(app)

# No CORS: the iOS app doesn't need it and the web pages are same-origin.
# No cookies either, set or read (tests/test_security_headers.py).

# Include routers
from app.routers import airline, aircraft, passenger, flight, ticket, settings as settings_router, status

app.include_router(airline.router, prefix=f"{API}/airline", tags=["airline"])

# System-level routers (no airline prefix)
app.include_router(status.router, prefix=f"{API}/status", tags=["status"])

# Airport router (public, no auth required)
from app.routers import airport
app.include_router(airport.router, prefix=f"{API}/airport", tags=["airport"])

# Boarding Pass routers
from app.routers import boarding_pass
app.include_router(
    boarding_pass.router,
    prefix=f"{API}/airline/{{airline_identifier}}/boardingpass",
    tags=["boardingpass"],
)
app.include_router(
    boarding_pass.public_router,
    prefix=f"{API}/boardingpass",
    tags=["boardingpass"],
)

# Airline-scoped routers (require airline_identifier in path)
app.include_router(
    aircraft.router,
    prefix=f"{API}/airline/{{airline_identifier}}/aircraft",
    tags=["aircraft"],
)
app.include_router(
    passenger.router,
    prefix=f"{API}/airline/{{airline_identifier}}/passenger",
    tags=["passenger"],
)
app.include_router(
    flight.router,
    prefix=f"{API}/airline/{{airline_identifier}}/flight",
    tags=["flight"],
)
app.include_router(
    ticket.router,
    prefix=f"{API}/airline/{{airline_identifier}}/ticket",
    tags=["ticket"],
)
app.include_router(
    settings_router.router,
    prefix=f"{API}/airline/{{airline_identifier}}/settings",
    tags=["settings"],
)

# Web pages (user-facing HTML - no auth required, unversioned)
from app.routers import pages
app.include_router(pages.router, prefix="/pages", tags=["pages"])

# Static files (images, CSS, JS)
# Resolve the "static" directory relative to this file so it works regardless
# of current working directory (pytest discovery, uvicorn from project root, etc).
BASE_DIR = Path(__file__).resolve().parent.parent  # server/app -> server
STATIC_DIR = BASE_DIR / "static"
if STATIC_DIR.exists():
    app.mount("/static", StaticFiles(directory=str(STATIC_DIR)), name="static")


@app.get("/health")
async def health_check():
    """Health check endpoint for load balancers and monitoring."""
    return {"status": "healthy"}


@app.get("/api")
async def api_info():
    """API discovery - available versions and info."""
    return {
        "name": "Fly Fun Boarding API",
        "current_version": settings.API_VERSION,
        "endpoints": {
            "api": f"/api/{settings.API_VERSION}",
            "pages": "/pages",
            "health": "/health",
        },
    }


@app.get("/")
async def root():
    """Root endpoint - API information."""
    return {
        "name": "Fly Fun Boarding API",
        "version": "1.0.0",
        "status": "running",
    }
