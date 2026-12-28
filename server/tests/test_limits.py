"""Limits on what callers can send and create."""
import uuid

import pytest

from app.config import settings
from app.core import limits
from app.core.limits import MAX_BODY_BYTES, RateLimiter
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
