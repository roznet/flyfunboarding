"""
Custom exception classes and handlers for consistent error responses.
"""
from fastapi import FastAPI, Request, HTTPException
from fastapi.responses import JSONResponse
from fastapi.encoders import jsonable_encoder
from fastapi.exceptions import RequestValidationError


class APIError(Exception):
    """Base API error with status code and detail."""

    def __init__(self, status_code: int, detail: str):
        self.status_code = status_code
        self.detail = detail
        super().__init__(detail)


class NotFoundError(APIError):
    """Resource not found (404)."""

    def __init__(self, resource: str, identifier: str):
        super().__init__(404, f"{resource} '{identifier}' not found")


class AuthenticationError(APIError):
    """Authentication failed (401)."""

    def __init__(self, detail: str = "Invalid Bearer Token"):
        super().__init__(401, detail)


class AuthorizationError(APIError):
    """Authorization failed (403)."""

    def __init__(self, detail: str = "Access denied"):
        super().__init__(403, detail)


def register_exception_handlers(app: FastAPI) -> None:
    """Register custom exception handlers for consistent error responses."""

    @app.exception_handler(APIError)
    async def api_error_handler(request: Request, exc: APIError) -> JSONResponse:
        return JSONResponse(
            status_code=exc.status_code,
            content={"detail": exc.detail, "status_code": exc.status_code},
        )

    @app.exception_handler(HTTPException)
    async def http_exception_handler(
        request: Request, exc: HTTPException
    ) -> JSONResponse:
        return JSONResponse(
            status_code=exc.status_code,
            content={"detail": exc.detail, "status_code": exc.status_code},
            headers=exc.headers,  # Retry-After
        )

    @app.exception_handler(RequestValidationError)
    async def validation_exception_handler(
        request: Request, exc: RequestValidationError
    ) -> JSONResponse:
        """Handle Pydantic validation errors with user-friendly messages."""
        errors = []
        for error in exc.errors():
            field = ".".join(str(x) for x in error["loc"][1:])  # Skip 'body' prefix
            errors.append(f"{field}: {error['msg']}")
        return JSONResponse(
            status_code=422,
            content={
                "detail": "; ".join(errors),
                "status_code": 422,
                "errors": jsonable_encoder(
                    # no "input": it echoes the request, credentials included
                    [{k: v for k, v in e.items() if k not in ("input", "ctx")} for e in exc.errors()]
                ),
            },
        )

    # No handler for Exception: core/security.py's RedactedErrorMiddleware answers 500 and
    # logs it without its message.
