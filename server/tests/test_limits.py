"""Limits on what callers can send and create."""
import uuid

import pytest
from fastapi.routing import APIRoute

from app.config import settings
from app.core import limits
from app.core.limits import MAX_BODY_BYTES, RateLimiter
from app.main import app
from app.services import boarding_pass_service
from tests.test_edit_and_delete import FLIGHT, airline, other  # noqa: F401 (fixtures)


def new_airline(name="T"):
    return {"apple_identifier": f"test.{uuid.uuid4().hex}", "airline_name": name}


async def test_huge_body_is_refused(client, api):
    response = await client.post(f"{api}/airline/create", json=new_airline("A" * 10_485_760))
    assert response.status_code == 413

    async def chunks():  # no Content-Length
        for _ in range(MAX_BODY_BYTES // 1000 + 2):
            yield b"A" * 1000
    response = await client.post(f"{api}/airline/create", content=chunks())
    assert response.status_code == 413


async def test_body_under_the_limit_arrives_whole(client, api):
    import json
    body = json.dumps({**new_airline(), "ignored": "x" * (MAX_BODY_BYTES - 500)}).encode()

    async def chunks():
        for i in range(0, len(body), 1000):
            yield body[i:i + 1000]
    response = await client.post(
        f"{api}/airline/create", content=chunks(), headers={"Content-Type": "application/json"}
    )
    assert response.status_code == 200


@pytest.mark.parametrize("path, body", [
    ("", {"airline_name": "x" * 101}),
    ("/aircraft/create", {"registration": "x" * 51, "type": "T"}),
    ("/aircraft/create", {"registration": "N1", "type": "x" * 101}),
    ("/passenger/create", {"formattedName": "x" * 201, "apple_identifier": ""}),
    ("/flight/plan/{aircraft}", {**FLIGHT, "gate": "x" * 101}),
    ("/flight/plan/{aircraft}", {**FLIGHT, "origin": {"icao": "x" * 11}}),
    ("/flight/amend/{flight}", {**FLIGHT, "flightNumber": "x" * 51}),
    ("/settings", {"customLabel": "x" * 101}),
])
async def test_long_text_is_refused(airline, path, body):  # noqa: F811
    path = path.format(
        aircraft=airline.aircraft["aircraft_identifier"], flight=airline.flight["flight_identifier"]
    )
    assert (await airline.call("POST", path, body)).status_code == 422


@pytest.mark.parametrize("sent, stored", [
    ("rgb(1,2,3)", "rgb(1,2,3)"),
    ("rgb(255, 0, 10)", "rgb(255, 0, 10)"),
    ("#bd9047", "#bd9047"),
    ("rgb(266, -9, 10)", "rgb(255, 0, 10)"),  # wide color from the iPhone
])
async def test_good_colors(airline, sent, stored):  # noqa: F811
    response = await airline.call("POST", "/settings", {"backgroundColor": sent})
    assert response.status_code == 200
    assert response.json()["backgroundColor"] == stored


@pytest.mark.parametrize("color", [
    "red} body{background:url(//evil.example/x)} .x{color:red", "rgb(1,2,3)}", "rgb(1,2,3)\n",
    "url(//evil.example)", "red", "", "#12345", "rgb(1,2)",
])
async def test_bad_colors(airline, color):  # noqa: F811
    for field in ("backgroundColor", "foregroundColor", "labelColor"):
        assert (await airline.call("POST", "/settings", {field: color})).status_code == 422


async def test_new_airlines_per_address(client, api):
    async def create(address, body=None):
        response = await client.post(
            f"{api}/airline/create", json=body or new_airline(), headers={"X-Real-IP": address}
        )
        return response.status_code

    mine = new_airline()
    assert [await create("192.0.2.1", mine)] + [await create("192.0.2.1") for _ in range(5)] == [200] * 5 + [429]
    assert await create("192.0.2.1", mine) == 200  # signing in again is not a new airline
    assert await create("192.0.2.2") == 200
    # one IPv6 network is one caller
    codes = [await create(f"2001:db8::{i}") for i in range(1, 7)]
    assert codes == [200] * 5 + [429]
    assert await create("2001:db8:0:1::1") == 200


def test_rate_limiter_forgets(monkeypatch):
    now = [0.0]
    monkeypatch.setattr(limits.time, "monotonic", lambda: now[0])
    limiter = RateLimiter(2, 10, max_keys=3)
    assert [limiter.allow("a") for _ in range(3)] == [True, True, False]
    now[0] = 10.0
    assert limiter.allow("a")
    for key in "bcde":
        limiter.allow(key)
    assert len(limiter._events) == 3


async def test_rows_per_airline(airline, other, monkeypatch):  # noqa: F811
    monkeypatch.setattr(limits, "MAX_ROWS", dict.fromkeys(limits.MAX_ROWS, 1))
    flight_path = f"/flight/plan/{airline.aircraft['aircraft_identifier']}"
    new = {
        "/aircraft/create": {"registration": "N9", "type": "T"},
        "/passenger/create": {"formattedName": "New", "apple_identifier": ""},
        flight_path: FLIGHT,
    }
    for path, body in new.items():
        assert (await airline.call("POST", path, body)).status_code == 409
    # editing what exists still works
    await airline.post("/aircraft/create", {**airline.aircraft, "registration": "N3"})
    await airline.post("/passenger/create", {**airline.passenger, "formattedName": "R"})
    ticket = f"/ticket/issue/{airline.flight['flight_identifier']}/{airline.passenger['passenger_identifier']}"
    await airline.post(ticket, {"seatNumber": "9Z"})


def lower(monkeypatch, name, limit):
    monkeypatch.setattr(limits, name, RateLimiter(limit, getattr(limits, name).period))


def aircraft_edit(airline):  # noqa: F811
    return airline.call("POST", "/aircraft/create", {**airline.aircraft, "registration": "N3"})


async def test_requests_per_address(airline, client, api, monkeypatch):  # noqa: F811
    lower(monkeypatch, "requests_minute", 3)
    paths = [f"{api}/status", f"{airline.url}/ticket/list", "/pages/yourBoardingPass"]
    for path in paths:  # signed in or not, they count together
        response = await client.get(path, headers={"X-Real-IP": "192.0.2.1"})
        assert response.status_code != 429
    refused = await client.get(paths[0], headers={"X-Real-IP": "192.0.2.1"})
    assert refused.status_code == 429
    assert refused.headers["Retry-After"] == "60"
    assert (await client.get(paths[0], headers={"X-Real-IP": "192.0.2.2"})).status_code != 429


async def test_requests_per_airline(airline, other, client, monkeypatch):  # noqa: F811
    lower(monkeypatch, "requests_minute", 3)

    async def read(who, address, headers=None):
        response = await client.get(
            f"{who.url}/ticket/list", headers={**(headers or who.headers), "X-Real-IP": address}
        )
        return response.status_code

    # requests that aren't signed in don't use up the airline's
    wrong = {"Authorization": "Bearer wrong"}
    assert [await read(airline, f"192.0.2.{i}", wrong) for i in range(5)] == [401] * 5
    assert [await read(airline, f"192.0.2.{i}") for i in range(10, 14)] == [200] * 3 + [429]
    assert await read(other, "192.0.2.20") == 200


@pytest.mark.parametrize("name, wait", [("writes_minute", "60"), ("writes_day", "3600")])
async def test_writes(airline, monkeypatch, name, wait):  # noqa: F811
    lower(monkeypatch, name, 2)
    passenger = {"formattedName": "New", "apple_identifier": ""}
    answers = [await airline.call("POST", "/passenger/create", passenger) for _ in range(3)]
    assert [r.status_code for r in answers] == [200, 200, 429]
    assert answers[-1].headers["Retry-After"] == wait
    assert (await airline.call("GET", "/passenger/list")).status_code == 200


@pytest.mark.parametrize("name", ["edits_minute", "edits_day"])
async def test_edits_that_rewrite_copies(airline, monkeypatch, name):  # noqa: F811
    lower(monkeypatch, name, 3)
    passenger = {**airline.passenger, "formattedName": "R"}
    amend = f"/flight/amend/{airline.flight['flight_identifier']}"
    assert (await aircraft_edit(airline)).status_code == 200
    assert (await airline.call("POST", "/passenger/create", passenger)).status_code == 200
    assert (await airline.call("POST", amend, FLIGHT)).status_code == 200
    assert (await aircraft_edit(airline)).status_code == 429
    assert (await airline.call("POST", "/passenger/create", passenger)).status_code == 429
    assert (await airline.call("POST", amend, FLIGHT)).status_code == 429
    # something new rewrites nothing
    await airline.post("/aircraft/create", {"registration": "N9", "type": "T"})


async def test_public_passes(airline, client, api, monkeypatch):  # noqa: F811
    lower(monkeypatch, "public_passes_minute", 2)
    ticket = airline.ticket["ticket_identifier"]
    paths = [f"/pages/yourBoardingPass/{ticket}", f"{api}/boardingpass/{ticket}/debug"]
    assert [(await client.get(p)).status_code for p in paths + paths[:1]] == [200, 200, 429]
    assert (await airline.call("GET", f"/boardingpass/{ticket}/debug")).status_code == 200


async def test_an_import_of_100_names_fits(airline):  # noqa: F811
    """The 4.0 app sends an import one passenger at a time, then reads the list."""
    for i in range(100):
        await airline.post("/passenger/create", {"formattedName": f"N{i}", "apple_identifier": ""})
    assert len((await airline.call("GET", "/passenger/list")).json()) == 101


def test_every_router_is_limited():
    """A new router must have limit_address too (main.py, LIMITED)."""
    not_limited = {
        route.path
        for route in app.routes
        if isinstance(route, APIRoute)
        and limits.limit_address not in [d.dependency for d in route.dependencies]
    }
    assert not_limited <= {"/", "/api", "/health"}


async def test_pass_error_has_no_details(airline, client, api, monkeypatch):  # noqa: F811
    def fail(self):
        raise RuntimeError("/app/certs/secret-path")
    monkeypatch.setattr(boarding_pass_service.BoardingPassService, "create_pass", fail)
    ticket_id = airline.ticket["ticket_identifier"]
    for response in (
        await client.get(f"{api}/boardingpass/{ticket_id}"),
        await airline.call("GET", f"/boardingpass/{ticket_id}"),
    ):
        assert response.status_code == 500
        assert "secret-path" not in response.text


async def test_docs_are_off(client):
    assert settings.DEBUG is False
    for path in ("/docs", "/redoc", "/openapi.json"):
        assert (await client.get(path)).status_code == 404
