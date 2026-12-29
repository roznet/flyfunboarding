"""
Headers of the public pages and passes (app/core/security.py), and no cookies anywhere.
All data here is invented.
"""
import re
from pathlib import Path

import pytest

from tests.airline_helper import Airline

APP_DIR = Path(__file__).resolve().parent.parent / "app"


@pytest.fixture
async def airline(client, api):
    airline = await Airline(client, api).setup()
    yield airline
    await airline.call("DELETE", "")


def csp_directives(header: str) -> dict[str, str]:
    directives = {}
    for part in header.split(";"):
        name, _, value = part.strip().partition(" ")
        directives[name] = value
    return directives


async def page(client, airline):
    return await client.get(f"/pages/yourBoardingPass/{airline.ticket['ticket_identifier']}")


async def test_page_has_a_strict_csp_with_a_fresh_nonce(client, airline):
    first, second = await page(client, airline), await page(client, airline)
    assert first.status_code == 200

    csp = csp_directives(first.headers["content-security-policy"])
    assert csp["default-src"] == "'none'"
    assert csp["script-src"] == "'self'"
    assert csp["form-action"] == "'none'"
    assert csp["frame-ancestors"] == "'none'"
    assert csp["base-uri"] == "'none'"
    assert "unsafe" not in first.headers["content-security-policy"]

    nonce = re.fullmatch(r"'self' 'nonce-([\w-]+)'", csp["style-src"]).group(1)
    assert f'<style nonce="{nonce}">' in first.text
    assert nonce not in second.headers["content-security-policy"]


async def test_page_has_no_inline_script(client, airline):
    html = (await page(client, airline)).text
    scripts = re.findall(r"<script\b([^>]*)>", html)
    assert scripts, "the page should load its scripts"
    for attributes in scripts:
        # a file from /static, or a data block the browser doesn't run
        assert 'src="/static/js/' in attributes or 'type="application/json"' in attributes
    assert not re.search(r"\son\w+\s*=", html), "no inline event handler"
    assert "javascript:" not in html


@pytest.mark.parametrize(
    "path",
    [
        "/pages/yourBoardingPass/{ticket}",
        "/pages/yourBoardingPass?ticket={ticket}",
        "/pages/yourBoardingPass",
        "/api/v1/boardingpass/{ticket}/debug",
        "/api/v1/boardingpass/{ticket}",
        "/api/v1/airline/{airline}/ticket/list",
        "/health",
    ],
)
async def test_pages_and_passes_are_not_cached_and_send_no_referrer(client, airline, path):
    path = path.format(ticket=airline.ticket["ticket_identifier"], airline=airline.identifier)
    response = await client.get(path, headers=airline.headers)
    assert response.headers["cache-control"] == "no-store"
    assert response.headers["referrer-policy"] == "no-referrer"
    assert response.headers["x-content-type-options"] == "nosniff"
    assert "frame-ancestors 'none'" in response.headers["content-security-policy"]


async def test_errors_get_the_headers_too(client):
    response = await client.get("/pages/yourBoardingPass/does-not-exist-anywhere")
    assert response.headers["cache-control"] == "no-store"
    assert "content-security-policy" in response.headers
    response = await client.get("/api/v1/nothing-here")
    assert response.status_code == 404
    assert response.headers["referrer-policy"] == "no-referrer"


async def test_static_files_can_be_cached(client):
    response = await client.get("/static/js/boarding_pass.js")
    assert response.status_code == 200
    assert "no-store" not in response.headers.get("cache-control", "")
    assert response.headers["x-content-type-options"] == "nosniff"


async def test_no_response_sets_a_cookie(client, airline):
    ticket = airline.ticket["ticket_identifier"]
    responses = [
        await page(client, airline),
        await client.get(f"/pages/yourBoardingPass?ticket={ticket}&lang=fr"),
        await client.get(f"/api/v1/boardingpass/{ticket}"),
        await client.get(f"/api/v1/boardingpass/{ticket}/debug"),
        await airline.call("GET", "/ticket/list"),
        await airline.call("GET", "/settings"),
        await airline.call("GET", f"/boardingpass/{ticket}"),
        await client.get("/api/v1/airline/unknown/ticket/list"),
        await client.get("/health"),
        await client.get("/static/css/boarding_pass.css"),
    ]
    for response in responses:
        assert "set-cookie" not in response.headers, response.url


def test_the_code_reads_and_sets_no_cookie():
    """The app has no session: nothing to steal from a browser that opened a pass."""
    pattern = re.compile(r"\.cookies\b|set_cookie|delete_cookie|\bCookie\(|SessionMiddleware")
    found = [
        f"{path.relative_to(APP_DIR)}:{n}"
        for path in APP_DIR.rglob("*.py")
        for n, line in enumerate(path.read_text().splitlines(), 1)
        if pattern.search(line)
    ]
    assert not found, f"cookie code: {found}"
