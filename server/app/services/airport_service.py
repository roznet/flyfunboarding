"""
Airport service for airport data access.

Reads app/data/airports.db, an extract of the airport table that the app ships
(scripts/build_airports_db.py), so that every airport a user can pick is known here.
Matches PHP Airport class behavior.
"""
from typing import Optional
from pathlib import Path
import logging
import sqlite3

logger = logging.getLogger(__name__)

AIRPORTS_DB = Path(__file__).parent.parent / "data" / "airports.db"


class AirportService:
    """Airport lookups by ident (ICAO code, or the local one for small airfields)."""

    @classmethod
    def get_airport_by_icao(cls, icao: str) -> Optional[dict]:
        """
        Get airport information by ICAO code.
        
        Matches PHP: Airport->getInfo()
        
        Args:
            icao: ICAO code (e.g., 'EGLL')
            
        Returns:
            Dictionary with airport information, or None if not found
        """
        try:
            db = sqlite3.connect(f"{AIRPORTS_DB.as_uri()}?mode=ro&immutable=1", uri=True)
            try:
                db.row_factory = sqlite3.Row
                row = db.execute(
                    "SELECT * FROM airports WHERE ident = ?", (icao.upper(),)
                ).fetchone()
            finally:
                db.close()
        except sqlite3.Error as e:
            # A pass without airport details is better than no pass
            logger.error(f"Error reading airport data: {e}")
            return None
        return dict(row) if row else None
    
    @classmethod
    def get_map_url(cls, icao: str) -> Optional[str]:
        """
        Get Google Maps URL for airport location.
        
        Matches PHP: Airport->getMapURL()
        
        Args:
            icao: ICAO code
            
        Returns:
            Google Maps URL, or None if airport not found
        """
        info = cls.get_airport_by_icao(icao)
        if not info or not info.get('latitude_deg') or not info.get('longitude_deg'):
            return None
        
        lat = info['latitude_deg']
        lon = info['longitude_deg']
        return f"https://www.google.com/maps/place/{lat},{lon}"
    
    @classmethod
    def get_city(cls, icao: str) -> Optional[str]:
        """
        Get airport city/municipality.
        
        Matches PHP: Airport->getCity()
        
        Args:
            icao: ICAO code
            
        Returns:
            City name, or None
        """
        info = cls.get_airport_by_icao(icao)
        return info.get('municipality') if info else None
    
    @classmethod
    def get_country(cls, icao: str) -> Optional[str]:
        """
        Get airport country code.
        
        Matches PHP: Airport->getCountry()
        
        Args:
            icao: ICAO code
            
        Returns:
            ISO country code, or None
        """
        info = cls.get_airport_by_icao(icao)
        return info.get('iso_country') if info else None
    
    @classmethod
    def get_location(cls, icao: str) -> Optional[dict[str, float]]:
        """
        Get airport coordinates.
        
        Matches PHP: Airport->getLocation()
        
        Args:
            icao: ICAO code
            
        Returns:
            Dictionary with 'latitude' and 'longitude', or None
        """
        info = cls.get_airport_by_icao(icao)
        if not info or not info.get('latitude_deg') or not info.get('longitude_deg'):
            return None
        
        return {
            'latitude': float(info['latitude_deg']),
            'longitude': float(info['longitude_deg'])
        }
