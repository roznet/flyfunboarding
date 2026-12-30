#!/usr/bin/env python3
"""Release pre-flight: are the gitignored files the app bundles real?

The app bundles files that are not in git. Two build phases hide their absence:
one creates an empty airports.db, the other copies secrets.sample.json to
secrets.json. A build from a fresh checkout can so succeed and ship an app that
finds no airport. This checks the files in the checkout, or, with --app, the
ones inside a built .app: what will really ship.

    python3 scripts/check_app_resources.py
    python3 scripts/check_app_resources.py --app <archive>/Products/Applications/flyfunboarding.app

Exit 0 = OK, 1 = blocking problem.
"""
from __future__ import annotations

import argparse
import json
import sqlite3
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent / "app" / "flyfunboarding"
PRODUCTION_URL = "https://boarding.flyfun.aero"
MIN_AIRPORTS = 8_000  # 8877 in the 2026-09 nav.db
# The timezone boundaries: about 105 MB, 34 kB and 3.4 kB. CI builds with empty stand-ins.
SHAPEFILE_MIN_BYTES = {"shp": 50_000_000, "dbf": 10_000, "shx": 1_000}


def check_secrets(path: Path) -> str:
    secrets = json.loads(path.read_text())
    url = secrets.get("flyfun_base_url")
    if url != PRODUCTION_URL:
        raise ValueError(f"flyfun_base_url is {url!r}, must be {PRODUCTION_URL!r}")
    if secrets.get("flyfun_api_version", "v1") != "v1":
        raise ValueError(f"flyfun_api_version is {secrets['flyfun_api_version']!r}, must be 'v1'")
    return f"server {url}"


def check_airports(path: Path) -> str:
    if path.stat().st_size == 0:
        raise ValueError("empty: the build phase created it. Copy the real one, or run make in app/flyfunboarding/python")
    db = sqlite3.connect(f"{path.resolve().as_uri()}?mode=ro&immutable=1", uri=True)
    try:
        columns = {row[1] for row in db.execute("PRAGMA table_info(airports)")}
        if "icao_code" not in columns:
            raise ValueError("no icao_code column, rzflight finds no airport in it: "
                             "run make -B airports.db in app/flyfunboarding/python")
        count = db.execute("SELECT COUNT(*) FROM airports").fetchone()[0]
    finally:
        db.close()
    if count < MIN_AIRPORTS:
        raise ValueError(f"only {count} airports, expected at least {MIN_AIRPORTS}")
    return f"{count} airports"


def check_shapefile(path: Path) -> str:
    size = path.stat().st_size
    minimum = SHAPEFILE_MIN_BYTES[path.suffix[1:]]
    if size < minimum:
        raise ValueError(f"{size} bytes, expected at least {minimum}")
    return f"{size} bytes"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--app", type=Path, help="check inside this built .app")
    args = parser.parse_args()

    # In the .app every resource is at the top level
    python_dir = args.app or ROOT / "python"
    shapes = args.app or python_dir / "timezones"
    checks = [
        ((args.app or ROOT) / "secrets.json", check_secrets),
        (python_dir / "airports.db", check_airports),
        *((shapes / f"combined-shapefile.{ext}", check_shapefile) for ext in SHAPEFILE_MIN_BYTES),
    ]
    failed = False
    for path, check in checks:
        try:
            print(f"OK   {path.name}: {check(path)}")
        except (OSError, ValueError, sqlite3.Error) as error:
            failed = True
            print(f"FAIL {path}: {error}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
