"""
The log holds no tokens, names, ticket ids or request bodies (as flyfun-forms'
test_request_hardening.py). All data here is invented.
"""
import logging

import pytest

from app.core.security import AccessLogRedactFilter, redact_path
from app.database.connection import engine
from app.services.boarding_pass_service import BoardingPassService
from tests.airline_helper import Airline

NAME = "Zebulon Quillfeather-Testcase"


@pytest.fixture
async def airline(client, api):
    airline = await Airline(client, api).setup(passenger_name=NAME)
    yield airline
    await airline.call("DELETE", "")


def server_log(caplog) -> str:
    """What the server logged: not the test client's own lines (httpx logs each request)."""
    return "\n".join(
        caplog.handler.format(record)
        for record in caplog.records
        if not record.name.startswith(("httpx", "httpcore"))
    )


def secrets_of(airline: Airline) -> list[str]:
    return [NAME, airline.token, airline.ticket["ticket_identifier"]]


async def test_a_whole_flow_logs_none_of_it(client, airline, caplog):
    caplog.set_level(logging.DEBUG)
    ticket = airline.ticket["ticket_identifier"]
    await airline.post(
        "/passenger/create", {"formattedName": NAME + " Junior", "apple_identifier": ""}
    )
    await airline.call("GET", f"/ticket/{ticket}")
    await airline.call("GET", f"/boardingpass/{ticket}")  # no certificate here: fails
    await client.get(f"/pages/yourBoardingPass/{ticket}")
    await client.get(f"/api/v1/boardingpass/{ticket}")  # fails the same way
    await airline.call("POST", "/settings", {"backgroundColor": NAME})  # 422
    await client.get(f"/api/v1/airline/{airline.identifier}/ticket/list",
                     headers={"Authorization": "Bearer wrong-" + airline.token})
    log = server_log(caplog)
    for secret in secrets_of(airline):
        assert secret not in log


async def test_unhandled_error_logs_type_and_route_not_message(
    client, airline, caplog, monkeypatch
):
    def boom(self):
        raise ValueError(f"could not use {NAME!r}")

    monkeypatch.setattr(BoardingPassService, "get_pass_data", boom)
    caplog.set_level(logging.DEBUG)
    ticket = airline.ticket["ticket_identifier"]

    response = await client.get(f"/api/v1/boardingpass/{ticket}/debug")

    assert response.status_code == 500
    assert response.json() == {"detail": "Internal server error", "status_code": 500}
    assert "Unhandled ValueError on GET /api/v1/boardingpass/…/debug" in server_log(caplog)
    log = server_log(caplog)
    for secret in secrets_of(airline):
        assert secret not in log


@pytest.mark.parametrize(
    "path, logged",
    [
        ("/pages/yourBoardingPass/0b6e8f0e-1c2d-4e5f-8a9b-0c1d2e3f4a5b",
         "/pages/yourBoardingPass/…"),
        ("/pages/yourBoardingPass?ticket=0b6e8f0e-1c2d-4e5f-8a9b-0c1d2e3f4a5b&lang=fr",
         "/pages/yourBoardingPass?…"),
        ("/api/v1/airline/5f1c0e6b9d8a7c6b5a4f3e2d1c0b9a8f7e6d5c4b/ticket/list",
         "/api/v1/airline/…/ticket/list"),
        ("/api/v1/airport/info/EGTF", "/api/v1/airport/info/EGTF"),
        ("/health", "/health"),
    ],
)
def test_access_log_lines_lose_identifiers_and_queries(path, logged):
    assert redact_path(path) == logged
    # as uvicorn.protocols.http logs it
    record = logging.LogRecord(
        "uvicorn.access", logging.INFO, __file__, 1,
        '%s - "%s %s HTTP/%s" %d', ("203.0.113.9:5000", "GET", path, "1.1", 200), None,
    )
    assert AccessLogRedactFilter().filter(record)
    assert record.getMessage() == f'203.0.113.9:5000 - "GET {logged} HTTP/1.1" 200'


def test_the_access_log_filter_is_installed():
    import app.main  # noqa: F401  installs it

    filters = logging.getLogger("uvicorn.access").filters
    assert any(isinstance(f, AccessLogRedactFilter) for f in filters)


def test_database_errors_do_not_quote_values():
    assert engine.sync_engine.hide_parameters
