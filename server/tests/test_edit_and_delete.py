"""Amend, edit and delete, as the app does, with the copies kept in flights and tickets."""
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
        self.passenger = passenger = await self.post(
            "/passenger/create", {"formattedName": "P", "apple_identifier": ""}
        )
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


async def names(airline):
    return [p["formattedName"] for p in (await airline.call("GET", "/passenger/list")).json()]


async def the_ticket(airline):
    return (await airline.call("GET", f"/ticket/{airline.ticket['ticket_identifier']}")).json()


async def test_edit_aircraft_in_place(airline, other):
    edited = await airline.post("/aircraft/create", {**airline.aircraft, "registration": "N2"})
    assert edited["aircraft_identifier"] == airline.aircraft["aircraft_identifier"]
    listed = (await airline.call("GET", "/aircraft/list")).json()
    assert [a["registration"] for a in listed] == ["N2"]

    # the copies have it, and nothing else of them changed
    flight = (await airline.call("GET", "/flight/list")).json()[0]
    assert flight["aircraft"]["registration"] == "N2"
    assert flight["aircraft"]["aircraft_identifier"] == edited["aircraft_identifier"]
    ticket = await the_ticket(airline)
    assert ticket["flight"]["aircraft"]["registration"] == "N2"
    assert (ticket["flight"]["gate"], ticket["seatNumber"]) == ("1", "2A")
    assert (await the_ticket(other))["flight"]["aircraft"]["registration"] == "N1"


async def test_edit_passenger_in_place(airline, other):
    edited = await airline.post("/passenger/create", {**airline.passenger, "formattedName": "Q"})
    assert edited["passenger_identifier"] == airline.passenger["passenger_identifier"]
    assert await names(airline) == ["Q"]
    ticket = await the_ticket(airline)
    assert ticket["passenger"]["formattedName"] == "Q"
    assert ticket["seatNumber"] == "2A"
    # still linked to it
    tickets = await airline.call("GET", f"/passenger/{edited['passenger_identifier']}/tickets")
    copy = tickets.json()[0]["passenger"]
    assert (copy["formattedName"], copy["passengerIdentifier"]) == ("Q", edited["passenger_identifier"])
    assert (await the_ticket(other))["passenger"]["formattedName"] == "P"


async def test_cannot_edit_another_airline(airline, other):
    """An identifier of another airline creates a new object here, theirs is untouched."""
    a = await airline.post("/aircraft/create", {**other.aircraft, "registration": "HACK"})
    p = await airline.post("/passenger/create", {**other.passenger, "formattedName": "HACK"})
    assert a["aircraft_identifier"] != other.aircraft["aircraft_identifier"]
    assert p["passenger_identifier"] != other.passenger["passenger_identifier"]
    assert (await other.call("GET", "/aircraft/list")).json()[0]["registration"] == "N1"
    assert await names(other) == ["P"]
    ticket = await the_ticket(other)
    assert ticket["passenger"]["formattedName"] == "P"
    assert ticket["flight"]["aircraft"]["registration"] == "N1"


async def test_contact_added_twice_is_one_passenger(airline, other):
    contact = {"apple_identifier": "410FE041-5C4E:ABPerson", "passenger_identifier": "410FE041-5C4E"}
    first = await airline.post("/passenger/create", {**contact, "formattedName": "Ann"})
    again = await airline.post("/passenger/create", {**contact, "formattedName": "Ann B"})
    assert again["passenger_identifier"] == first["passenger_identifier"]
    assert await names(airline) == ["P", "Ann B"]
    # the same contact in another airline is its own passenger
    elsewhere = await other.post("/passenger/create", {**contact, "formattedName": "Ann C"})
    assert elsewhere["passenger_identifier"] != first["passenger_identifier"]
    assert await names(airline) == ["P", "Ann B"]


async def test_passengers_without_contact_stay_separate(airline):
    for name in ("Same", "Same"):
        await airline.post("/passenger/create", {"formattedName": name, "apple_identifier": ""})
    assert await names(airline) == ["P", "Same", "Same"]


async def test_ticket_has_the_identifiers_the_app_needs_to_edit_it(airline):
    """The app edits a ticket by issuing it again, with the identifiers found inside it."""
    flight_id = airline.flight["flight_identifier"]
    passenger_id = airline.passenger["passenger_identifier"]
    listed = [
        (await airline.call("GET", path)).json()[0]
        for path in ("/ticket/list", f"/flight/{flight_id}/tickets", f"/passenger/{passenger_id}/tickets")
    ]
    for ticket in [airline.ticket, await the_ticket(airline), *listed]:
        assert ticket["flight"]["flight_identifier"] == flight_id
        assert ticket["flight"]["flight_id"] == airline.flight["flight_id"]
        assert ticket["flight"]["aircraft"]["aircraft_identifier"] == airline.aircraft["aircraft_identifier"]
        assert ticket["passenger"]["passenger_identifier"] == passenger_id

    again = await airline.post(
        f"/ticket/issue/{flight_id}/{passenger_id}", {**listed[0], "seatNumber": "3C"}
    )
    assert again["ticket_identifier"] == airline.ticket["ticket_identifier"]
    assert (await the_ticket(airline))["seatNumber"] == "3C"


async def test_custom_label_can_be_empty(airline, client, api):
    path = f"/ticket/issue/{airline.flight['flight_identifier']}/{airline.passenger['passenger_identifier']}"
    assert (await airline.post(path, {"seatNumber": "1A", "customLabelValue": ""}))["customLabelValue"] == ""
    ticket_id = airline.ticket["ticket_identifier"]
    boarding_pass = (await client.get(f"{api}/boardingpass/{ticket_id}/debug")).json()
    assert "custom-label" not in str(boarding_pass)
    # not sent at all: the default
    assert (await airline.post(path, {"seatNumber": "1A"}))["customLabelValue"] == "1"


async def test_counts(airline, other):
    """Each list counts its own flights or tickets."""
    async def counts(what):
        rows = (await airline.call("GET", f"/{what}/list")).json()
        return [(r["stats"][0]["table"], r["stats"][0]["count"]) for r in rows]

    await airline.post("/aircraft/create", {"registration": "UNUSED", "type": "X"})
    await airline.post("/passenger/create", {"formattedName": "Unused", "apple_identifier": ""})
    empty = await airline.post(f"/flight/plan/{airline.aircraft['aircraft_identifier']}", FLIGHT)
    assert empty["flight_identifier"]
    assert await counts("aircraft") == [("Flights", 2), ("Flights", 0)]
    assert await counts("passenger") == [("Tickets", 1), ("Tickets", 0)]
    assert await counts("flight") == [("Tickets", 1), ("Tickets", 0)]
