"""
Fly Fun Boarding API - FastAPI Application Entry Point
"""
import asyncio
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import Depends, FastAPI
from fastapi.staticfiles import StaticFiles

from app.config import settings
from app.database.connection import AsyncSessionLocal, engine
from app.database.tables import airline_tokens, airline_users
from app.services import airline_link
from app.core.exceptions import register_exception_handlers
from app.core.limits import BodySizeLimitMiddleware, limit_address, limit_public_pass
from app.core.security import (
    RedactedErrorMiddleware,
    SecurityHeadersMiddleware,
    install_access_log_filter,
)
from sqlalchemy import text

# API route prefix from config (e.g. /api/v1)
API = settings.api_prefix

# On every router: requests per address (core/limits.py)
LIMITED = [Depends(limit_address)]
PUBLIC_PASS = [Depends(limit_public_pass)]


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
    # What became of our FlyFun users: asked at startup, then every hour
    refresh = None
    if settings.FLYFUN_SIGNIN:
        refresh = asyncio.create_task(airline_link.run_refresh_hourly(AsyncSessionLocal))
    yield
    # Shutdown: dispose engine
    if refresh is not None:
        refresh.cancel()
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

app.include_router(airline.router, prefix=f"{API}/airline", tags=["airline"], dependencies=LIMITED)

# System-level routers (no airline prefix)
app.include_router(status.router, prefix=f"{API}/status", tags=["status"], dependencies=LIMITED)

# Airport router (public, no auth required)
from app.routers import airport
app.include_router(airport.router, prefix=f"{API}/airport", tags=["airport"], dependencies=LIMITED)

# Boarding Pass routers
from app.routers import boarding_pass
app.include_router(
    boarding_pass.router,
    prefix=f"{API}/airline/{{airline_identifier}}/boardingpass",
    tags=["boardingpass"],
    dependencies=LIMITED,
)
app.include_router(
    boarding_pass.public_router,
    prefix=f"{API}/boardingpass",
    tags=["boardingpass"],
    dependencies=LIMITED + PUBLIC_PASS,
)

# Airline-scoped routers (require airline_identifier in path)
app.include_router(
    aircraft.router,
    prefix=f"{API}/airline/{{airline_identifier}}/aircraft",
    tags=["aircraft"],
    dependencies=LIMITED,
)
app.include_router(
    passenger.router,
    prefix=f"{API}/airline/{{airline_identifier}}/passenger",
    tags=["passenger"],
    dependencies=LIMITED,
)
app.include_router(
    flight.router,
    prefix=f"{API}/airline/{{airline_identifier}}/flight",
    tags=["flight"],
    dependencies=LIMITED,
)
app.include_router(
    ticket.router,
    prefix=f"{API}/airline/{{airline_identifier}}/ticket",
    tags=["ticket"],
    dependencies=LIMITED,
)
app.include_router(
    settings_router.router,
    prefix=f"{API}/airline/{{airline_identifier}}/settings",
    tags=["settings"],
    dependencies=LIMITED,
)

# Web pages (user-facing HTML - no auth required, unversioned)
from app.routers import pages
app.include_router(
    pages.router, prefix="/pages", tags=["pages"], dependencies=LIMITED + PUBLIC_PASS
)

# The privacy policy, linked from the App Store
from app.routers import privacy
app.include_router(privacy.router, tags=["pages"], dependencies=LIMITED)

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
