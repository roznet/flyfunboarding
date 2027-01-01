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
| `FLYFUN_SIGNIN` | false | Turns on `airline/flyfun`, `airline/{id}/link` and `airline/unlink` (404 while off), and the hourly question about FlyFun users |
| `FLYFUN_URL` | https://weather.flyfun.aero | Where tickets are redeemed and users asked about; https only unless `DEBUG` (`Settings.flyfun_problems()`, the lifespan refuses to start) |
| `FLYFUN_APP` | boarding | Ticket audience |
| `LINKED_TOKEN_DAYS` | 90 | Life of a linked airline's tokens |
| `API_VERSION` | v1 | Builds `api_prefix` → `/api/v1` |

## Database

### Tables (`database/tables.py`)

All entity tables follow the same pattern: numeric `_id` (PK), string `_identifier` (UUID, unique), `airline_id` (FK), `json_data` (JSON column), `modified` (timestamp).

- **Airlines** — root entity. `airline_identifier` = SHA1 of `apple_identifier`, or 40 random hex characters for an airline made by FlyFun sign-in (which has no `apple_identifier` and stores a random `key_name` instead, `ffb-` + 32 hex). No Apple id may start with `ffb-` (legacy create 422, identity tokens and FlyFun Apple subs refused), so an airline can never name another one's key files.
- **AirlineTokens** — SHA-256 of access tokens, one row per sign-in, `revoked` timestamp. FK to Airlines. Not from the PHP schema; created at startup if missing.
- **AirlineUsers** — the FlyFun user (`user_id`, primary key) of an airline (`airline_id`, unique, FK with cascade), `created`. One airline per user and one user per airline. Created at startup if missing.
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

- **Airline** — `airline_name`, `apple_identifier` ("" for a FlyFun airline), `key_name` (never sent). `signing_key_name()` / `signature_service.airline_key_name(json)` give the key files' name: `key_name`, else `apple_identifier`. Use them, never `apple_identifier`, to find keys
- **Aircraft** — `registration`, `type`
- **Passenger** — `formatted_name`, `first_name`, `middle_name`, `last_name`, `apple_identifier`
- **Flight** — `origin` (Airport), `destination` (Airport), `gate`, `flight_number`, `aircraft` (Aircraft), `scheduled_departure_date`
- **Ticket** — `passenger` (Passenger), `flight` (Flight), `seat_number`, `custom_label_value`
- **Airport** — `icao`, with methods: `get_info()`, `get_location()`, `get_map_url()`, `fit_name(maxlen)`
- **Settings** — `background_color`, `foreground_color`, `label_color`, `custom_label`, `custom_label_enabled`

## Auth System (`app/dependencies.py`)

Authentication is per-route via FastAPI dependency injection (not middleware).

### CurrentAirline
Extracts `airline_identifier` from URL path + Bearer token from header. The token is one issued by a verified Sign in with Apple (`ffb_...`, stored hashed in `AirlineTokens`), or, for app versions before that, the airline's `apple_identifier`: only until `LEGACY_AUTH_UNTIL` and only while the airline has no `AirlineTokens` row. Returns `AirlineContext(airline_id, airline_identifier, airline_data, token_id)`. For an airline linked to a FlyFun user it then runs `airline_link.check_linked_access` (next section). Details in `server/AUTH_EXPLANATION.md`.

### FlyFun sign-in (issue #22)
The rule: boarding never holds `JWT_SECRET`, the shared database password or a FlyFun login, and has no access to FlyFun's database, not even to read. The app signs in to FlyFun on the weather server, asks it for a 60 s ticket for `boarding` (flyfun-common `designs/app-ticket.md`) and sends only the ticket.
- **`POST airline/flyfun`** `{ticket, airline_name?}`: `services/flyfun_ticket.redeem` posts it to `FLYFUN_URL/auth/app-ticket/redeem` (httpx, TLS checked, no redirects, no proxy from the environment, 10 s). 200 gives `user_id`, `provider`, `provider_sub`; 401 → our 401; anything else (404, 422, 429, 5xx, a redirect, unreachable, an odd body) → 503. Before redeeming: refuse what can't be a ticket, and per caller at most 10 tries and 3 refused tickets a minute (FlyFun allows boarding 60 redeems a minute in all, so one caller must not use them up; a few addresses still could, a limit of the contract). A ticket is accepted only in this body, never a URL. Then `airline_link.find_or_make_airline`: the linked airline; else, for an Apple FlyFun account, the unlinked airline `sha1(provider_sub)`; else a new airline (`check_new_airline`, random identifier and key name). Concurrent sign-ins: the link's unique keys decide, the loser rolls back and looks again (a new transaction, since InnoDB's REPEATABLE READ snapshot wouldn't show the winner's rows). Returns the airline and a new `ffb_` token, as `airline/create`.
- **What we know of the user** is in the link, `AirlineUsers`: `user_id`, `handle` (FlyFun's name for this user when we ask about them, given at each redeem), and the last answer: `state`, `valid_after`, `checked`, `deleted_since` (epoch seconds).
- **`POST airline/{id}/link`** `{ticket}`, with an `ffb_` token of the airline **issued in the last 10 minutes** (`FRESH_TOKEN_S`): its owner just signed in with Apple. Older: 403, before the ticket is used, and the app asks for Apple once. The unverified Apple-id Bearer is refused. 409 if the airline or the user is linked elsewhere, nothing changed; a user's own airline with no aircraft, passenger, flight or ticket is deleted (with its keys) and replaced. "No data" is judged in a new transaction that starts by locking both airlines: what was added while FlyFun answered is seen, and what comes later waits. Linking twice to the same user is a no-op. Tokens already issued stay.
- **`POST airline/unlink`** `{identity_token, nonce}`: the owner takes the airline back with a new Sign in with Apple, whatever the state of the FlyFun account. Ends all the airline's tokens and gives a new one. No Bearer: the Apple id says which airline. An airline made by FlyFun sign-in has no Apple id, so it can't be unlinked. A FlyFun account of the same Apple id finds the airline again at its next sign-in.
- **Every request on a linked airline** (`check_linked_access`) reads only our own database: an `ffb_` token, issued less than `LINKED_TOKEN_DAYS` ago, counted from the link for tokens older than it (AirlineTokens has no last-used column); `state` is `active`; and `valid_after` is not after the token's `created`. Any other `state` than `active`, `unknown` included, refuses access until the user signs in again with FlyFun, which writes a fresh answer. This covers Apple tokens of a linked airline too: a FlyFun "log out everywhere" ends them. If FlyFun hasn't answered for a week (`STALE_AFTER_S`): 503, except in `DEBUG`, or with `FLYFUN_SIGNIN` off: nobody asks then, and the last answer stays.
- **The hourly question** (`airline_link.refresh`, at startup then every hour, a task in the lifespan): one `POST /auth/app-ticket/users` for all the links (`services/flyfun_users.py`, 500 handles a call), and the answers are stored. So a suspension, a deletion or "log out everywhere" takes up to an hour to reach boarding, and boarding works on when weather is down. Only new FlyFun sign-ins need weather. A sign-in that would make a new airline runs the same refresh first (`follow_merged_accounts`, so a merge since the last hour is followed); a lock keeps it and the hourly one from running together.
- **Deleting an airline** (data and key files): only when FlyFun answers `deleted`, and again at least 20 h after the first time (`CONFIRM_AFTER_S`; `deleted_since` is stored, so a restart changes nothing). However many are deleted at once. `unknown`, no answer or an odd one deletes nothing; `unknown` refuses access until the user signs in again.
- **Merged accounts**: FlyFun answers with the user the account became, and the link follows. A user without an airline who signs in before that is asked about first (`follow_merged_accounts`), so they don't get a second one. If both had an airline, both stay: signing in finds the survivor's, the other one works on the devices that have it.
- Tests: `tests/test_flyfun_signin.py` against `tests/fake_flyfun.py`, a fake that follows the contract.

### SystemAuth
Validates Bearer token matches `settings.SECRET`. Used for admin/system endpoints.

### No Auth
`airline/create`, `airline/flyfun`, `airline/unlink` and public `boardingpass/` endpoints need no Bearer token. `airline/create` verifies the Apple identity token in its body (`services/apple_identity.py`) and returns a new access token (`services/token_service.py`).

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
| POST | `airline/unlink` | Apple identity token | Disconnect the airline from FlyFun, get a new access token |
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
| GET | `/privacy` | Public | The privacy policy: the repo's `PRIVACY.md` as a page |

## Services (`app/services/`)

### BoardingPassService
Builds Apple Wallet PKPass files. Assembles pass.json with header/primary/secondary/auxiliary/back fields, QR barcode with cryptographic signature, location triggers at origin/destination airports. Uses `passes-rs-py` to generate the `.pkpass` zip.

### SignatureService
RSA key management per airline. Creates/loads key pairs from `KEYS_PATH/{base_name}.pem/.pub` (private key mode 600). `base_name` is the caller-supplied `apple_identifier`, so `airline/create` and the service both refuse anything that isn't a plain file name (`KEY_NAME_PATTERN`). Produces signature digests combining SHA256 hash (using SECRET) and optional RSA signature for ticket verification.

### AirportService
Airport lookups by ident in `app/data/airports.db`: name, city, country, location, IATA code. `scripts/build_airports_db.py` adds the airports the app ships to it, because users pick airports from those, and never removes one: app versions up to 3.1 offer the whole world (2023 data), 4.0 only FlyFun's `nav.db` (Europe, North America, Caribbean). Not `euro_aip`: it adds about 75 packages.

## Core (`app/core/`)

### Exceptions
`NotFoundError`, `AuthenticationError`, `AuthorizationError` with consistent JSON responses. Registered via `register_exception_handlers(app)`. There is no handler for `Exception`: unhandled errors go to `RedactedErrorMiddleware` (below).

### Security (`core/security.py`)
The rule: boarding runs next to FlyFun apps holding passport data, and a break-in here must not help anyone into them (`CLAUDE.md`, "Things that bite"). Middleware order in `main.py`, outermost first: `SecurityHeadersMiddleware` → `RedactedErrorMiddleware` → `BodySizeLimitMiddleware` → routes.
- **Headers**: every response has `Referrer-Policy: no-referrer` (a page's address holds the ticket id), `nosniff`, and `Cache-Control: no-store` except `/static`. `/pages` and `/privacy` get a strict CSP (`default-src 'none'`, scripts only from `/static`, `form-action`/`frame-ancestors`/`base-uri 'none'`, `img-src 'self' data:` for the QR code image) with a per-request nonce in `request.state.csp_nonce` for the page's one inline `<style>`, which holds the airline's colors as CSS variables. Everything else gets `default-src 'none'; frame-ancestors 'none'`.
- **No inline script**: the page's script is `static/js/boarding_pass.js`; the QR data is a `<script type="application/json">` block (not run, `tojson` escapes `<`). Colors are checked again when the page is built (`check_color`, default if invalid), since rows saved before the API checked colors may hold anything.
- **Logs**: unhandled errors are logged as type + route without identifiers + code lines, never the message (it often quotes the value). Starlette would log the message and re-raise to uvicorn; `RedactedErrorMiddleware` sits inside it and doesn't re-raise. uvicorn's access log goes through `AccessLogRedactFilter`: identifiers (16+ hex/dash characters) and query strings become `…`. The engine has `hide_parameters=True`, so SQL errors don't quote names or tokens.
- **No cookies**, set or read. `tests/test_security_headers.py` checks the code for cookie use.
- **Routes**: `tests/test_route_access.py` lists every route from the OpenAPI description. A route is either under `/airline/{airline_identifier}` (then it must answer 401 with no token or another airline's token) or in its `PUBLIC_ROUTES`, so a new public route is a visible choice.

### Limits (`core/limits.py`)
Registration is open, so everything a caller sends or creates is bounded: request body 64 KB (413), text lengths in the request schemas (422), new airlines per address and day (429; address from Caddy's `X-Real-IP`, counted in memory, so one server process), rows per airline (409, `MAX_ROWS`). Colors must be `rgb(r, g, b)` or `#rrggbb`: they go in the page's style sheet. Response schemas have no lengths, so older data can always be read.

Requests are limited too (429 with `Retry-After`), per address before sign-in is checked and per airline after it, so nobody else can use up an airline's share:

| What | Limit | Why this much |
|---|---|---|
| Any API or page request | 400 a minute | Real use peaks at 25 |
| Writes | 250 a minute, 2,000 a day | A CSV import is up to 100 writes in a row |
| Edits of an aircraft, flight or passenger | 60 a minute, 300 a day | Each rewrites the copies in up to `MAX_ROWS` flights and tickets, in the MySQL other apps share |
| Passes and pages without sign-in (address only) | 60 a minute | Signing takes CPU; a group behind one address fits |

A new router needs `dependencies=LIMITED` in `main.py` (`tests/test_limits.py` checks), and a new edit that rewrites copies calls `limit_edit`. The app shows a 429 as "The server refused the request" and doesn't retry.

### Localization
Language detection: query param → Accept-Language → default `en`. Supports en/fr/de/es. Used by boarding pass HTML page for field labels and disclaimers.

## Key Design Decisions

1. **JSON columns** — Entity data lives in `json_data`, IDs in separate columns. Matches PHP schema.
2. **Exclude defaults** — `to_json()` omits fields matching defaults, matching PHP `JsonHelper`.
3. **camelCase aliases** — Python uses `snake_case`, JSON uses `camelCase` via Pydantic aliases.
4. **Naive datetime handling** — MySQL stores naive datetimes; code appends `+00:00` for ISO 8601 compliance (iOS requires timezone in ISO 8601).
5. **Embedded objects** — Tickets embed full passenger + flight objects in `json_data`, and flights their aircraft (denormalized for fast reads). So every edit must also update the copies, as `flight/amend`, `aircraft/create` and `passenger/create` do.
6. **P12 extraction** — If cert is `.p12`, extracts PEM cert and key at runtime using `cryptography` library.
