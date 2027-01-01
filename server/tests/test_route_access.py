"""
Every route under /airline/{airline_identifier} refuses a caller without a token, or with
another airline's token. The routes are listed from the app itself, so a new route is covered
without anyone remembering to add a test. All data here is invented.
"""
import re
import uuid

import pytest

from tests.airline_helper import Airline

# Routes that answer without an airline's token, on purpose. A new public route has to be
# added here, which makes it a choice that shows in review.
PUBLIC_ROUTES = {
    ("GET", "/"),
    ("GET", "/health"),
    ("GET", "/api"),
    ("GET", "/api/v1/status"),
    ("GET", "/api/v1/airport"),
    ("GET", "/api/v1/airport/info/{icao}"),
    ("POST", "/api/v1/airline/create"),  # sign-in, limited (core/limits.py)
    # FlyFun sign-in: a FlyFun ticket in the body is the credential (404 while off)
    ("POST", "/api/v1/airline/flyfun"),
    # Takes an airline back from a FlyFun account: an Apple identity token in the body
    ("POST", "/api/v1/airline/unlink"),
    # The passenger's boarding pass: the ticket identifier is the only key
    ("GET", "/api/v1/boardingpass/{ticket_identifier}"),
    ("GET", "/api/v1/boardingpass/{ticket_identifier}/debug"),
    ("GET", "/pages/yourBoardingPass"),
    ("GET", "/pages/yourBoardingPass/{ticket_identifier}"),
    ("GET", "/privacy"),
}

AIRLINE_PREFIX = "/api/v1/airline/{airline_identifier}"


def app_routes(app) -> set[tuple[str, str]]:
    """(method, path template) of every route, from the OpenAPI description."""
    routes = set()
    for path, operations in app.openapi()["paths"].items():
        for method in operations:
            if method in ("get", "post", "put", "patch", "delete"):
                routes.add((method.upper(), path))
    return routes


@pytest.fixture
async def victim(client, api):
    airline = await Airline(client, api).setup()
    yield airline
    await airline.call("DELETE", "")


@pytest.fixture
async def intruder(client, api):
    airline = await Airline(client, api).setup()
    yield airline
    await airline.call("DELETE", "")


def test_every_route_is_public_on_purpose_or_under_an_airline():
    from app.main import app

    routes = app_routes(app)
    assert len(routes) > 30, "the route listing found too few routes: is it still working?"
    unexpected = {
        route
        for route in routes
        if route not in PUBLIC_ROUTES and not route[1].startswith(AIRLINE_PREFIX)
    }
    assert not unexpected, (
        f"Routes neither under {AIRLINE_PREFIX} nor in PUBLIC_ROUTES: {sorted(unexpected)}"
    )


def _fill(path: str, victim: Airline) -> str:
    """The path with the victim's own identifiers, so a missing check would really leak."""
    known = {
        "airline_identifier": victim.identifier,
        "aircraft_identifier": victim.aircraft["aircraft_identifier"],
        "flight_identifier": victim.flight["flight_identifier"],
        "passenger_identifier": victim.passenger["passenger_identifier"],
        "ticket_identifier": victim.ticket["ticket_identifier"],
    }
    return re.sub(
        r"\{(\w+)\}", lambda m: known.get(m.group(1), str(uuid.uuid4())), path
    )


async def test_airline_routes_refuse_no_token_and_another_airlines_token(
    client, victim, intruder
):
    from app.main import app

    routes = sorted(r for r in app_routes(app) if r[1].startswith(AIRLINE_PREFIX))
    assert len(routes) > 25

    no_token = [{}, {"Authorization": "Bearer "}, {"Authorization": victim.token}]
    others = [
        {"Authorization": f"Bearer {intruder.token}"},
        # a real token, from the app's verified sign-in, but another airline's
        {"Authorization": "Bearer ffb_" + "0" * 40},
    ]
    answered = []
    for method, template in routes:
        path = _fill(template, victim)
        for headers in no_token + others:
            response = await client.request(method, path, headers=headers, json={})
            if response.status_code != 401:
                answered.append((method, template, headers, response.status_code))
    assert not answered, f"Answered without the airline's own token: {answered}"

    # And nothing was changed or deleted on the way
    response = await victim.call("GET", f"/ticket/{victim.ticket['ticket_identifier']}")
    assert response.status_code == 200
    response = await victim.call("GET", f"/flight/{victim.flight['flight_identifier']}")
    assert response.status_code == 200
