"""
Build app/data/airports.db, the airport table shipped with the server.

    python scripts/build_airports_db.py ../app/flyfunboarding/python/airports.db

The source is the app's airports.db (OurAirports data, public domain): users pick airports
from it, so the server must know the same ones.
"""
import sqlite3
import sys
from pathlib import Path

COLUMNS = (
    "ident, name, municipality, iso_country, latitude_deg, longitude_deg, "
    "elevation_ft, iata_code, type"
)
TARGET = Path(__file__).parent.parent / "app" / "data" / "airports.db"


def build(source: Path, target: Path = TARGET) -> int:
    with sqlite3.connect(f"{source.resolve().as_uri()}?mode=ro", uri=True) as db:
        rows = db.execute(f"SELECT {COLUMNS} FROM airports ORDER BY ident").fetchall()

    target.unlink(missing_ok=True)
    db = sqlite3.connect(target)
    db.execute(
        "CREATE TABLE airports (ident TEXT PRIMARY KEY, name TEXT, municipality TEXT, "
        "iso_country TEXT, latitude_deg REAL, longitude_deg REAL, elevation_ft INTEGER, "
        "iata_code TEXT, type TEXT) WITHOUT ROWID"
    )
    db.executemany(
        "INSERT INTO airports VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
        # '' and NULL both mean unknown in the source
        [[None if value == "" else value for value in row] for row in rows],
    )
    db.commit()
    db.execute("VACUUM")
    db.close()
    return len(rows)


if __name__ == "__main__":
    print(f"{build(Path(sys.argv[1]))} airports in {TARGET}")
