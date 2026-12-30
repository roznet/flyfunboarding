"""A throwaway airline for tests. All names and data here are invented."""
import uuid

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

    async def setup(
        self,
        airline_name="T",
        aircraft=None,
        flight=None,
        passenger_name="P",
        ticket=None,
    ):
        """Every text can be changed, for tests with hostile text."""
        apple_id = f"test.{uuid.uuid4().hex}"
        response = await self.client.post(
            f"{self.api}/airline/create",
            json={"apple_identifier": apple_id, "airline_name": airline_name},
        )
        assert response.status_code == 200, response.text
        self.identifier = response.json()["airline_identifier"]
        self.url = f"{self.api}/airline/{self.identifier}"
        self.token = apple_id
        self.headers = {"Authorization": f"Bearer {apple_id}"}
        self.aircraft = await self.post(
            "/aircraft/create", aircraft or {"registration": "N1", "type": "SR22"}
        )
        self.flight = await self.post(
            f"/flight/plan/{self.aircraft['aircraft_identifier']}", flight or FLIGHT
        )
        self.passenger = passenger = await self.post(
            "/passenger/create", {"formattedName": passenger_name, "apple_identifier": ""}
        )
        self.ticket = await self.post(
            f"/ticket/issue/{self.flight['flight_identifier']}/{passenger['passenger_identifier']}",
            ticket or {"seatNumber": "2A", "customLabelValue": "3"},
        )
        return self
