"""
Test airport endpoints using httpx.

These tests match the PHP AirportController:
- GET /v1/airport?icao=XXXX
- GET /v1/airport/info/{icao}
"""
import pytest
from httpx import AsyncClient


@pytest.mark.asyncio
async def test_get_airport_by_query_param(client: AsyncClient):
    """Test getting airport by ICAO query parameter."""
    # Test with a well-known airport (London Heathrow)
    response = await client.get("/api/v1/airport", params={"icao": "EGLL"})
    
    assert response.status_code == 200
    data = response.json()
    assert data["ident"] == "EGLL"
    assert "name" in data
    assert "municipality" in data
    assert "iso_country" in data
    assert "latitude_deg" in data
    assert "longitude_deg" in data
    print(f"✅ Retrieved airport: {data['name']}")


@pytest.mark.asyncio
async def test_get_airport_by_path(client: AsyncClient):
    """Test getting airport by ICAO path parameter."""
    # Test with another well-known airport (JFK)
    response = await client.get("/api/v1/airport/info/KJFK")
    
    assert response.status_code == 200
    data = response.json()
    assert data["ident"] == "KJFK"
    assert "name" in data
    assert "municipality" in data
    print(f"✅ Retrieved airport: {data['name']}")


@pytest.mark.asyncio
async def test_get_airport_not_found_query(client: AsyncClient):
    """Test getting non-existent airport via query param."""
    response = await client.get("/api/v1/airport", params={"icao": "XXXX"})
    
    assert response.status_code == 400
    data = response.json()
    assert "not found" in data["detail"].lower()
    print("✅ Not found error handled correctly (query param)")


@pytest.mark.asyncio
async def test_get_airport_not_found_path(client: AsyncClient):
    """Test getting non-existent airport via path."""
    response = await client.get("/api/v1/airport/info/XXXX")
    
    assert response.status_code == 400
    data = response.json()
    assert "not found" in data["detail"].lower()
    print("✅ Not found error handled correctly (path)")


@pytest.mark.asyncio
async def test_get_airport_missing_icao(client: AsyncClient):
    """Test getting airport without ICAO parameter."""
    response = await client.get("/api/v1/airport")
    
    assert response.status_code == 400
    data = response.json()
    assert "not found" in data["detail"].lower()
    print("✅ Missing ICAO parameter handled correctly")


@pytest.mark.asyncio
async def test_get_airport_case_insensitive(client: AsyncClient):
    """Test that ICAO codes are case-insensitive."""
    # Test with lowercase
    response_lower = await client.get("/api/v1/airport/info/egll")
    assert response_lower.status_code == 200
    data_lower = response_lower.json()
    
    # Test with uppercase
    response_upper = await client.get("/api/v1/airport/info/EGLL")
    assert response_upper.status_code == 200
    data_upper = response_upper.json()
    
    # Should return same airport
    assert data_lower["ident"] == data_upper["ident"]
    print("✅ Case-insensitive ICAO handling works")


@pytest.mark.parametrize("ident", [
    "' OR '1'='1", "EGLL' --", "EGLL;", "EGLL\n", "%", "", "X' UNION SELECT * FROM sqlite_master --",
])
def test_unexpected_ident_is_not_found(ident):
    from app.services.airport_service import AirportService

    assert AirportService.get_airport_by_icao(ident) is None


@pytest.mark.asyncio
async def test_injection_through_the_endpoint(client: AsyncClient):
    response = await client.get("/api/v1/airport", params={"icao": "X' OR '1'='1"})
    assert response.status_code == 400


def test_small_airfield_is_known():
    from app.services.airport_service import AirportService

    assert AirportService.get_city("55H") == "Atlanta"
    assert AirportService.get_location("55H") is not None


def test_missing_data_is_not_an_error(monkeypatch, tmp_path):
    from app.services import airport_service

    monkeypatch.setattr(airport_service, "AIRPORTS_DB", tmp_path / "missing.db")
    assert airport_service.AirportService.get_airport_by_icao("EGLL") is None


@pytest.mark.parametrize("info, expected", [
    ({"name": "Short Field", "municipality": "Town"}, "Short Field"),
    ({"name": "A Very Long Airport Name Indeed", "municipality": "Town"}, "Town"),
    ({"name": "A Very Long Airport Name Indeed", "municipality": None}, "A Very Long Airport Name Indeed"),
])
def test_label_that_fits(monkeypatch, info, expected):
    from app.models.airport import Airport
    from app.services.airport_service import AirportService

    monkeypatch.setattr(AirportService, "get_airport_by_icao", lambda icao: info)
    assert Airport(icao="EGLL").fit_name(20) == expected
