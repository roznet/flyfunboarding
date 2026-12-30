# Install

run `make`

# sources

- timezones directory from https://github.com/evansiroky/timezone-boundary-builder
- airport database from flyfun-apps' `data/nav.db` (`airports.py`), itself built from
  https://github.com/davidmegginson/ourairports-data. Covers Europe, North America and the
  Caribbean. To update it: `make -B airports.db`, then the server's list
  (`server/scripts/build_airports_db.py`)

