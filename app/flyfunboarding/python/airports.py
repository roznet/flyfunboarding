#!/usr/bin/env python3
"""
Build airports.db, the airports and runways the app ships, from FlyFun's nav.db.

    ./airports.py [path to nav.db]

nav.db is built by flyfun-apps (tools/build_nav_db.py; OurAirports data, public domain) with
the columns rzflight reads (`icao_code`). Only its airports and runways are copied: the rest,
waypoints and procedures, is most of its 35 MB. Afterwards update the server's list too:
server/scripts/build_airports_db.py.
"""
import sqlite3
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
TARGET = HERE / "airports.db"
TABLES = ("airports", "runways")


def default_source() -> Path:
    # next to the main checkout, also from a worktree
    git_dir = subprocess.run(
        ["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
        cwd=HERE, capture_output=True, text=True, check=True,
    ).stdout.strip()
    return Path(git_dir).parent.parent / "flyfun-apps" / "main" / "data" / "nav.db"


def build(source: Path, target: Path = TARGET) -> int:
    partial = target.with_suffix(".partial")
    partial.unlink(missing_ok=True)
    db = sqlite3.connect(partial)
    try:
        db.execute("ATTACH ? AS nav", (f"{source.resolve(strict=True)}",))
        columns = {row[1] for row in db.execute("PRAGMA nav.table_info(airports)")}
        if "icao_code" not in columns:
            raise SystemExit(f"{source}: no airports.icao_code, rzflight would find no airport")
        schema = db.execute(
            "SELECT sql FROM nav.sqlite_master WHERE tbl_name IN (?, ?) AND sql IS NOT NULL"
            " ORDER BY type DESC",  # tables before indexes
            TABLES,
        ).fetchall()
        for (sql,) in schema:
            db.execute(sql)
        for table in TABLES:
            db.execute(f"INSERT INTO main.{table} SELECT * FROM nav.{table}")
        db.commit()
        db.execute("DETACH nav")
        db.execute("VACUUM")
        count = db.execute("SELECT COUNT(*) FROM airports").fetchone()[0]
    finally:
        db.close()
    partial.replace(target)
    return count


if __name__ == "__main__":
    source = Path(sys.argv[1]) if len(sys.argv) > 1 else default_source()
    if not source.is_file():
        sys.exit(f"no {source}: check out flyfun-apps beside this repo, or run ./airports.py <nav.db>")
    print(f"{build(source)} airports from {source}")
