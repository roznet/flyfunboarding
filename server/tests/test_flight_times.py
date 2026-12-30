"""The departure time as the boarding pass and its page show it (issue #4)."""

import pytest

from app.models.flight import Flight


def shown(zone: str, departure: str) -> str:
    flight = Flight.model_validate(
        {
            "origin": {"icao": "KJFK", "timezone_identifier": zone},
            "destination": {"icao": "EGLL", "timezone_identifier": "Europe/London"},
            "gate": "1",
            "flightNumber": "TEST1",
            "aircraft": {"registration": "N1TEST", "type": "C172"},
            "scheduledDepartureDate": departure,
        }
    )
    return flight.format_scheduled_departure_date()


@pytest.mark.parametrize(
    ("zone", "departure", "expected"),
    [
        # In the origin's time zone, without naming it
        ("America/New_York", "2026-06-19T12:00:00Z", "Fri Jun 19, 08:00"),
        # Clocks go back at 02:00: 01:00 to 01:59 comes twice, only then is the zone added
        ("America/New_York", "2026-11-01T04:59:00Z", "Sun Nov 01, 00:59"),
        ("America/New_York", "2026-11-01T05:30:00Z", "Sun Nov 01, 01:30 EDT"),
        ("America/New_York", "2026-11-01T06:30:00Z", "Sun Nov 01, 01:30 EST"),
        ("America/New_York", "2026-11-01T07:00:00Z", "Sun Nov 01, 02:00"),
        ("Europe/London", "2026-10-25T00:30:00Z", "Sun Oct 25, 01:30 BST"),
        ("Europe/London", "2026-10-25T01:30:00Z", "Sun Oct 25, 01:30 GMT"),
        # A zone without letters shows its offset
        ("Atlantic/Azores", "2026-10-25T00:30:00Z", "Sun Oct 25, 00:30 +00"),
        ("Atlantic/Azores", "2026-10-25T01:30:00Z", "Sun Oct 25, 00:30 -01"),
        # Clocks go forward: an hour is skipped, none comes twice
        ("America/New_York", "2026-03-08T06:59:00Z", "Sun Mar 08, 01:59"),
        ("America/New_York", "2026-03-08T07:00:00Z", "Sun Mar 08, 03:00"),
        # No zone known: as stored
        ("", "2026-11-01T05:30:00Z", "Sun Nov 01, 05:30"),
    ],
)
def test_departure_shown(zone, departure, expected):
    assert shown(zone, departure) == expected
