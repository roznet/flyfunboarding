"""Routes the app uses that were lost in the move from PHP: amend a flight, delete an aircraft."""
import uuid

import pytest

FLIGHT = {
    "origin": {"icao": "EGTF", "timezone_identifier": "Europe/London"},
    "destination": {"icao": "LFAT"},
    "gate": "1",
    "flightNumber": "FF1",
    "scheduledDepartureDate": "2027-01-10T09:00:00Z",
}


class Airline:
    """A throwaway airline with one aircraft, flight, passenger and ticket."""

    def __init__(self, client, api):
        self.client, self.api = client, api

    async def call(self, method, path, body=None):
        return await self.client.request(method, self.url + path, json=body, headers=self.headers)

    async def post(self, path, body):
        response = await self.call("POST", path, body)
        assert response.status_code == 200, response.text
        return response.json()

    async def setup(self):
        apple_id = f"test.{uuid.uuid4().hex}"
        response = await self.client.post(
            f"{self.api}/airline/create", json={"apple_identifier": apple_id, "airline_name": "T"}
        )
        self.url = f"{self.api}/airline/{response.json()['airline_identifier']}"
        self.headers = {"Authorization": f"Bearer {apple_id}"}
        self.aircraft = await self.post("/aircraft/create", {"registration": "N1", "type": "SR22"})
        self.flight = await self.post(f"/flight/plan/{self.aircraft['aircraft_identifier']}", FLIGHT)
        passenger = await self.post("/passenger/create", {"formattedName": "P", "apple_identifier": "x"})
        self.ticket = await self.post(
            f"/ticket/issue/{self.flight['flight_identifier']}/{passenger['passenger_identifier']}",
            {"seatNumber": "2A", "customLabelValue": "3"},
        )
        return self


@pytest.fixture
async def airline(client, api):
    airline = await Airline(client, api).setup()
    yield airline
    await airline.call("DELETE", "")


@pytest.fixture
async def other(client, api):
    airline = await Airline(client, api).setup()
    yield airline
    await airline.call("DELETE", "")


async def test_amend_changes_flight_ticket_and_pass(airline, client, api):
    path = f"/flight/amend/{airline.flight['flight_identifier']}"
    # like the app: the whole flight, here with another aircraft
    body = {**airline.flight, "gate": "7", "scheduledDepartureDate": "2027-01-11T10:30:00Z",
            "destination": {"icao": "LFMD"}, "aircraft": {"registration": "OTHER", "type": "X"}}
    amended = await airline.post(path, body)
    assert amended["flight_identifier"] == airline.flight["flight_identifier"]
    assert amended["flight_id"] == airline.flight["flight_id"]
    assert amended["gate"] == "7"
    assert amended["aircraft"]["registration"] == "N1"

    listed = (await airline.call("GET", "/flight/list")).json()
    assert [(f["gate"], f["destination"]["icao"]) for f in listed] == [("7", "LFMD")]

    ticket_id = airline.ticket["ticket_identifier"]
    ticket = (await airline.call("GET", f"/ticket/{ticket_id}")).json()
    assert ticket["flight"]["gate"] == "7"
    assert ticket["flight"]["scheduledDepartureDate"].startswith("2027-01-11T10:30:00")
    assert (ticket["seatNumber"], ticket["customLabelValue"]) == ("2A", "3")
    assert ticket["passenger"]["formattedName"] == "P"

    boarding_pass = (await client.get(f"{api}/boardingpass/{ticket_id}/debug")).json()
    assert boarding_pass["relevantDate"] == "2027-01-11T10:30:00+00:00"
    assert "LFMD" in str(boarding_pass["boardingPass"]["primaryFields"])


async def test_amend_only_touches_that_flight(airline, other):
    second = await airline.post(f"/flight/plan/{airline.aircraft['aircraft_identifier']}", FLIGHT)
    await airline.post(f"/flight/amend/{second['flight_identifier']}", {**FLIGHT, "gate": "9"})
    ticket = await airline.call("GET", f"/ticket/{airline.ticket['ticket_identifier']}")
    assert ticket.json()["flight"]["gate"] == "1"

    # another airline's flight, and an unknown one
    for flight_id in (other.flight["flight_identifier"], str(uuid.uuid4())):
        response = await airline.call("POST", f"/flight/amend/{flight_id}", {**FLIGHT, "gate": "9"})
        assert response.status_code == 404
    assert (await other.call("GET", "/flight/list")).json()[0]["gate"] == "1"


async def test_delete_aircraft_with_its_flights_and_tickets(airline, other):
    path = f"/aircraft/{airline.aircraft['aircraft_identifier']}"
    assert (await other.call("DELETE", path)).status_code == 404
    assert (await airline.call("GET", path)).status_code == 200

    assert (await airline.call("DELETE", path)).status_code == 200
    for what in ("aircraft", "flight", "ticket"):
        assert (await airline.call("GET", f"/{what}/list")).json() == []
    assert len((await airline.call("GET", "/passenger/list")).json()) == 1
    assert (await airline.call("DELETE", path)).status_code == 404
    assert len((await other.call("GET", "/ticket/list")).json()) == 1
