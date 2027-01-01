"""
Response headers and log hygiene.

Boarding runs next to FlyFun apps that hold passport data, so a break-in here must not help
anyone get into them (CLAUDE.md, "Things that bite"). This module keeps what the server hands
out and what it writes in its log to the minimum:

- every response: no Referer sent on from our pages (the address holds the ticket id), no
  MIME sniffing, and no caching except for /static;
- the public pages (/pages, /privacy): a strict Content-Security-Policy, with a nonce for the one inline
  style block (the airline's colors). There is no inline script: the page's scripts are files
  under /static/js;
- unhandled errors: logged with the exception type, the route and the code lines, never the
  exception's message, which often quotes the value that failed (a name, a token);
- uvicorn's access log: identifiers (tickets, airlines, ...) and query strings taken out of
  the paths, since a ticket id is all it takes to open a boarding pass.
"""
import logging
import re
import secrets
import traceback

from starlette.responses import JSONResponse

logger = logging.getLogger(__name__)

PAGES_PREFIX = "/pages"
PRIVACY_PATH = "/privacy"
STATIC_PREFIX = "/static"


def page_csp(nonce: str) -> str:
    """Content-Security-Policy of the HTML pages."""
    return "; ".join(
        [
            "default-src 'none'",
            "script-src 'self'",
            f"style-src 'self' 'nonce-{nonce}'",
            # data: for the QR code, which qrcode.min.js draws as a data: image
            "img-src 'self' data:",
            "form-action 'none'",
            "frame-ancestors 'none'",
            "base-uri 'none'",
        ]
    )


# Everything else is JSON, a .pkpass or a static file: nothing to run, nothing to frame
OTHER_CSP = "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"


class SecurityHeadersMiddleware:
    """Adds the security headers above. For the pages, puts the nonce in request.state.csp_nonce."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)

        path = scope.get("path", "")
        is_page = path in (PAGES_PREFIX, PRIVACY_PATH) or path.startswith(PAGES_PREFIX + "/")
        is_static = path.startswith(STATIC_PREFIX + "/")

        headers = {
            b"referrer-policy": b"no-referrer",
            b"x-content-type-options": b"nosniff",
        }
        if is_page:
            nonce = secrets.token_urlsafe(16)
            scope.setdefault("state", {})["csp_nonce"] = nonce
            headers[b"content-security-policy"] = page_csp(nonce).encode()
            headers[b"x-frame-options"] = b"DENY"
        else:
            headers[b"content-security-policy"] = OTHER_CSP.encode()
        if not is_static:
            headers[b"cache-control"] = b"no-store"

        async def send_with_headers(message):
            if message["type"] == "http.response.start":
                kept = [
                    (name, value)
                    for name, value in message.get("headers", [])
                    if name.lower() not in headers
                ]
                message = {**message, "headers": kept + list(headers.items())}
            await send(message)

        await self.app(scope, receive, send_with_headers)


# Identifiers in paths: uuids (tickets, passengers, flights, aircraft), sha1 hex (airlines)
_IDENTIFIER = re.compile(r"(?<![^/])[0-9A-Fa-f-]{16,}(?![^/])")


def redact_path(path: str) -> str:
    """The path without identifiers and without its query string, for the log."""
    path, has_query, _ = path.partition("?")
    path = _IDENTIFIER.sub("…", path)
    return path + ("?…" if has_query else "")


class RedactedErrorMiddleware:
    """
    Turn unhandled exceptions into a bare 500, logging no exception message (as flyfun-forms).

    Logs the exception type, the route without identifiers and the stack frames (file, line,
    code), never the message or local values. Starlette's own error middleware would log the
    whole exception, message included, and re-raise it to uvicorn, which logs it again: this
    one sits inside it and doesn't re-raise.
    """

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)

        response_started = False

        async def tracking_send(message):
            nonlocal response_started
            if message["type"] == "http.response.start":
                response_started = True
            await send(message)

        try:
            await self.app(scope, receive, tracking_send)
        except Exception as exc:
            logger.error(
                "Unhandled %s on %s %s\n%s",
                type(exc).__name__,
                scope.get("method"),
                redact_path(scope.get("path", "")),
                "".join(traceback.format_tb(exc.__traceback__)),
            )
            if not response_started:
                response = JSONResponse(
                    {"detail": "Internal server error", "status_code": 500}, status_code=500
                )
                await response(scope, receive, send)


class AccessLogRedactFilter(logging.Filter):
    """
    Takes identifiers out of uvicorn's access log lines.

    uvicorn logs `'%s - "%s %s HTTP/%s" %d'` with (client, method, path?query, version,
    status): the path is the third argument.
    """

    def filter(self, record: logging.LogRecord) -> bool:
        args = record.args
        if isinstance(args, tuple) and len(args) >= 3 and isinstance(args[2], str):
            record.args = args[:2] + (redact_path(args[2]),) + args[3:]
        return True


def install_access_log_filter() -> None:
    """Idempotent: uvicorn configures its loggers before it imports the app."""
    access = logging.getLogger("uvicorn.access")
    if not any(isinstance(f, AccessLogRedactFilter) for f in access.filters):
        access.addFilter(AccessLogRedactFilter())
