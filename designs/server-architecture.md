# Server Architecture

FastAPI server for issuing boarding passes with Apple Wallet PKPass generation. Migrated from PHP, preserving the same MySQL schema and JSON serialization behavior.

## Stack

- **Framework**: FastAPI (async)
- **Database**: MySQL via SQLAlchemy Core + aiomysql (async)
- **Models**: Pydantic v2 with PHP-compatible JSON serialization
- **PKPass**: `passes-rs-py` (Rust-based Apple Wallet pass generator)
- **Crypto**: RSA key pairs per airline for ticket signatures
- **Templates**: Jinja2 for passenger-facing HTML pages

## Layers

```
config.py → Settings (env vars, paths, API version)
    ↓
database/connection.py → async engine, get_db() dependency
database/tables.py → SQLAlchemy Core table definitions
database/repository.py → BaseRepository<T> with airline scoping
    ↓
models/*.py → Pydantic models (BaseJsonModel with PHP-compat serialization)
schemas/*.py → Request/response validation schemas
    ↓
dependencies.py → Auth (CurrentAirline, SystemAuth, DbSession)
    ↓
routers/*.py → API endpoints
services/*.py → Business logic (BoardingPassService, SignatureService, AirportService)
core/*.py → Exceptions, localization
```

## Config (`app/config.py`)

`Settings` extends `pydantic_settings.BaseSettings`. Priority order: environment variables, then `server/.env.secrets` (secrets: `DB_PASSWORD`, `SECRET`, `CERTIFICATE_PASSWORD`), then `server/.env` (plain config). Both files are resolved from `server/`, not the current directory. A custom dotenv source turns off python-dotenv's `${VAR}` interpolation, so secret values are literal. The lifespan refuses to start if `DB_PASSWORD` or `SECRET` is empty (`Settings.missing_secrets()`). In Docker the secrets arrive as environment variables through compose `env_file:`; see [deployment.md](deployment.md).

| Setting | Default | Purpose |
|---------|---------|---------|
| `DB_HOST/PORT/USER/PASSWORD/NAME` | localhost:3306/flyfunboarding | MySQL connection |
| `CERTIFICATE_PATH` | certs/certificate.pem | Apple Wallet signing cert |
| `CERTIFICATE_PASSWORD` | "" | P12 password (if using P12) |
| `KEYS_PATH` | keys/ | RSA key pair storage |
| `IMAGES_PATH` | images/ | PKPass icon/logo images |
| `SECRET` | "" | Shared secret for ticket hashing |
| `USE_PUBLIC_KEY_SIGNATURE` | True | Enable RSA ticket signatures |
| `APPLE_APP_IDS` | net.ro-z.flyfunboarding | Bundle ids accepted in Apple identity tokens |
| `LEGACY_AUTH_UNTIL` | none | Last day for unverified (Apple id only) sign-in |
| `API_VERSION` | v1 | Builds `api_prefix` → `/api/v1` |

## Database

### Tables (`database/tables.py`)

All entity tables follow the same pattern: numeric `_id` (PK), string `_identifier` (UUID, unique), `airline_id` (FK), `json_data` (JSON column), `modified` (timestamp).

- **Airlines** — root entity. `airline_identifier` = SHA1 of `apple_identifier`.
- **AirlineTokens** — SHA-256 of access tokens, one row per sign-in, `revoked` timestamp. FK to Airlines. The only table not from the PHP schema; created at startup if missing.
- **Settings** — one-to-one with Airlines. Colors, custom label config.
- **Aircrafts** — registration, type. FK to Airlines.
- **Passengers** — names, apple_identifier. FK to Airlines.
- **Flights** — origin/destination/gate/aircraft/departure. FK to Airlines + Aircrafts.
- **Tickets** — passenger + flight + seat. FK to Airlines + Passengers + Flights.

### Repository Pattern (`database/repository.py`)

`BaseRepository<T>` provides airline-scoped CRUD:
- `get_by_identifier(identifier, airline_id, db)` — most lookups
- `direct_get_by_identifier(identifier, db)` — public endpoints (no airline scoping)
- `list_with_stats(airline_id, db, join_tables)` — list with COUNT/MAX from related tables
- `create_or_update(data, airline_id, db)` — MySQL `INSERT ... ON DUPLICATE KEY UPDATE`

Concrete: `AircraftRepository`, `PassengerRepository`, `FlightRepository`, `TicketRepository`.

## Models (`app/models/`)

### BaseJsonModel (`models/base.py`)

All models extend `BaseJsonModel` which provides PHP-compatible serialization:
- `to_json()` — excludes fields matching defaults (matches PHP `JsonHelper::toJson()`)
- `unique_identifier()` — override to add extra fields (e.g., IDs)
- DateTime → ISO 8601 with timezone (`+00:00` appended to naive datetimes)
- timedelta → ISO 8601 duration (`PT2H30M0S`)
- Fields use camelCase aliases to match PHP JSON keys

### Key Models

- **Airline** — `airline_name`, `apple_identifier`
- **Aircraft** — `registration`, `type`
- **Passenger** — `formatted_name`, `first_name`, `middle_name`, `last_name`, `apple_identifier`
- **Flight** — `origin` (Airport), `destination` (Airport), `gate`, `flight_number`, `aircraft` (Aircraft), `scheduled_departure_date`
- **Ticket** — `passenger` (Passenger), `flight` (Flight), `seat_number`, `custom_label_value`
- **Airport** — `icao`, with methods: `get_info()`, `get_location()`, `get_map_url()`, `fit_name(maxlen)`
- **Settings** — `background_color`, `foreground_color`, `label_color`, `custom_label`, `custom_label_enabled`

## Auth System (`app/dependencies.py`)

Authentication is per-route via FastAPI dependency injection (not middleware).

### CurrentAirline
Extracts `airline_identifier` from URL path + Bearer token from header. The token is one issued by a verified Sign in with Apple (`ffb_...`, stored hashed in `AirlineTokens`), or, for app versions before that, the airline's `apple_identifier`: only until `LEGACY_AUTH_UNTIL` and only while the airline has no `AirlineTokens` row. Returns `AirlineContext(airline_id, airline_identifier, airline_data, token_id)`. Details in `server/AUTH_EXPLANATION.md`.

### SystemAuth
Validates Bearer token matches `settings.SECRET`. Used for admin/system endpoints.

### No Auth
`airline/create` and public `boardingpass/` endpoints need no Bearer token. `airline/create` verifies the Apple identity token in its body (`services/apple_identity.py`) and returns a new access token (`services/token_service.py`).

## Routers (`app/routers/`)

### Route Registration (`main.py`)

All API routes use `settings.api_prefix` (default `/api/v1`):

```
/api/v1/airline — airline management (create = no auth)
/api/v1/airline/{id}/aircraft — aircraft CRUD (airline auth)
/api/v1/airline/{id}/passenger — passenger CRUD (airline auth)
/api/v1/airline/{id}/flight — flight planning (airline auth)
/api/v1/airline/{id}/ticket — ticket issuance (airline auth)
/api/v1/airline/{id}/settings — airline settings (airline auth)
/api/v1/airline/{id}/boardingpass — PKPass download (airline auth)
/api/v1/boardingpass — PKPass download (public, no auth)
/api/v1/airport — airport info lookup (public)
/api/v1/status — health check
/pages — HTML pages (public)
/static — static files
/health — infra health check
```

### Key Endpoints

| Method | Path | Auth | Purpose |
|--------|------|------|---------|
| POST | `airline/create` | Apple identity token | Sign in: create the airline, get an access token |
| POST | `airline/{id}` | Airline | Rename airline |
| DELETE | `airline/{id}/token` | Airline | Sign out (revoke this token) |
| POST | `aircraft/create` | Airline | Create aircraft, or edit the one with the `aircraft_identifier` sent |
| POST | `passenger/create` | Airline | Create passenger, or edit the one with the `passenger_identifier` or (contact) `apple_identifier` sent |
| DELETE | `aircraft/{aircraft_id}` | Airline | Delete aircraft, its flights and their tickets |
| POST | `flight/amend/{flight_id}` | Airline | Change a flight, also in its tickets |
| POST | `flight/plan/{aircraft_id}` | Airline | Plan a flight |
| POST | `ticket/issue/{flight_id}/{passenger_id}` | Airline | Issue ticket |
| POST | `ticket/verify` | Airline | Verify ticket signature |
| GET | `boardingpass/{ticket_id}` | Public | Download PKPass file |
| GET | `/pages/yourBoardingPass/{ticket_id}` | Public | Boarding pass HTML page |

## Services (`app/services/`)

### BoardingPassService
Builds Apple Wallet PKPass files. Assembles pass.json with header/primary/secondary/auxiliary/back fields, QR barcode with cryptographic signature, location triggers at origin/destination airports. Uses `passes-rs-py` to generate the `.pkpass` zip.

### SignatureService
RSA key management per airline. Creates/loads key pairs from `KEYS_PATH/{base_name}.pem/.pub` (private key mode 600). `base_name` is the caller-supplied `apple_identifier`, so `airline/create` and the service both refuse anything that isn't a plain file name (`KEY_NAME_PATTERN`). Produces signature digests combining SHA256 hash (using SECRET) and optional RSA signature for ticket verification.

### AirportService
Airport lookups by ident in `app/data/airports.db`: name, city, country, location, IATA code. The file is an extract of the table the app ships (`scripts/build_airports_db.py`), because users pick airports from that one. Not `euro_aip`: its database only covers Europe, and it adds about 75 packages.

## Core (`app/core/`)

### Exceptions
`NotFoundError`, `AuthenticationError`, `AuthorizationError` with consistent JSON responses. Registered via `register_exception_handlers(app)`. There is no handler for `Exception`: unhandled errors go to `RedactedErrorMiddleware` (below).

### Security (`core/security.py`)
The rule: boarding runs next to FlyFun apps holding passport data, and a break-in here must not help anyone into them (`CLAUDE.md`, "Things that bite"). Middleware order in `main.py`, outermost first: `SecurityHeadersMiddleware` → `RedactedErrorMiddleware` → `BodySizeLimitMiddleware` → routes.
- **Headers**: every response has `Referrer-Policy: no-referrer` (a page's address holds the ticket id), `nosniff`, and `Cache-Control: no-store` except `/static`. `/pages` gets a strict CSP (`default-src 'none'`, scripts only from `/static`, `form-action`/`frame-ancestors`/`base-uri 'none'`, `img-src 'self' data:` for the QR code image) with a per-request nonce in `request.state.csp_nonce` for the page's one inline `<style>`, which holds the airline's colors as CSS variables. Everything else gets `default-src 'none'; frame-ancestors 'none'`.
- **No inline script**: the page's script is `static/js/boarding_pass.js`; the QR data is a `<script type="application/json">` block (not run, `tojson` escapes `<`). Colors are checked again when the page is built (`check_color`, default if invalid), since rows saved before the API checked colors may hold anything.
- **Logs**: unhandled errors are logged as type + route without identifiers + code lines, never the message (it often quotes the value). Starlette would log the message and re-raise to uvicorn; `RedactedErrorMiddleware` sits inside it and doesn't re-raise. uvicorn's access log goes through `AccessLogRedactFilter`: identifiers (16+ hex/dash characters) and query strings become `…`. The engine has `hide_parameters=True`, so SQL errors don't quote names or tokens.
- **No cookies**, set or read. `tests/test_security_headers.py` checks the code for cookie use.
- **Routes**: `tests/test_route_access.py` lists every route from the OpenAPI description. A route is either under `/airline/{airline_identifier}` (then it must answer 401 with no token or another airline's token) or in its `PUBLIC_ROUTES`, so a new public route is a visible choice.

### Limits (`core/limits.py`)
Registration is open, so everything a caller sends or creates is bounded: request body 64 KB (413), text lengths in the request schemas (422), new airlines per address and day (429; address from Caddy's `X-Real-IP`, counted in memory, so one server process), rows per airline (409). Colors must be `rgb(r, g, b)` or `#rrggbb`: they go in the page's style sheet. Response schemas have no lengths, so older data can always be read.

### Localization
Language detection: query param → Accept-Language → default `en`. Supports en/fr/de/es. Used by boarding pass HTML page for field labels and disclaimers.

## Key Design Decisions

1. **JSON columns** — Entity data lives in `json_data`, IDs in separate columns. Matches PHP schema.
2. **Exclude defaults** — `to_json()` omits fields matching defaults, matching PHP `JsonHelper`.
3. **camelCase aliases** — Python uses `snake_case`, JSON uses `camelCase` via Pydantic aliases.
4. **Naive datetime handling** — MySQL stores naive datetimes; code appends `+00:00` for ISO 8601 compliance (iOS requires timezone in ISO 8601).
5. **Embedded objects** — Tickets embed full passenger + flight objects in `json_data`, and flights their aircraft (denormalized for fast reads). So every edit must also update the copies, as `flight/amend`, `aircraft/create` and `passenger/create` do.
6. **P12 extraction** — If cert is `.p12`, extracts PEM cert and key at runtime using `cryptography` library.
