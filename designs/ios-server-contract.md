# iOS–Server Contract

API contract between the iOS app and the FastAPI server. Covers URL construction, authentication, JSON serialization, date formats, and boarding pass sharing.

## URL Construction

### iOS Side (`Secrets.swift`)

The app reads `flyfun_base_url` and `flyfun_api_version` from `secrets.json`:

```swift
// API: {base_url}/api/{version}/
var flyfunApiUrl: URL {
    URL(string: "\(flyfunBaseUrlString)/api/\(flyfunApiVersion)/")!
}

// Pages: {base_url}/pages/
var flyfunPagesUrl: URL {
    URL(string: "\(flyfunBaseUrlString)/pages/")!
}
```

`secrets.json` example:
```json
{
    "flyfun_base_url": "https://boarding.flyfun.aero",
    "flyfun_api_version": "v1",
    "flyfun_weather_url": "https://weather.flyfun.aero"
}
```

`flyfun_weather_url` is FlyFun Weather, for FlyFun sign-in, tickets and flight import only (the value above is the default when missing). On the simulator `flyfun_base_url_simulator` and `flyfun_weather_url_simulator` come first. Google sign-in comes back to the app through the `flyfunboarding://` scheme of `Info.plist`.

### URL Building (`RemoteService.swift`)

All API calls build paths relative to `flyfunApiUrl`:

```swift
// With airline scope:
"airline/{airlineIdentifier}/{resource}/{action}"

// Without airline scope (registration):
"airline/create"
```

Using `URL(string: path, relativeTo: baseUrl)` — paths must NOT start with `/`.

### Server Side (`config.py`)

```python
api_prefix = f"/api/{API_VERSION}"  # → "/api/v1"
```

Routes registered as `f"{api_prefix}/airline"`, `f"{api_prefix}/boardingpass"`, etc.

## Authentication

### Pattern

Bearer token in `Authorization` header: the `token` returned by `airline/create`.

```
POST airline/create
{ "identity_token": "<ASAuthorizationAppleIDCredential.identityToken>",
  "nonce": "<raw nonce, 16-256 chars>",       // request.nonce = SHA-256 hex of it
  "airline_name": "My Airline" }              // optional: omitted keeps the current name (new airline: "My Airline")
-> airline fields + "token": "ffb_..."        // shown once: keep it in the Keychain
```

App side: `InitialSigninView` gets the identity token, `RemoteService.signIn` sends it, and `Settings.signedIn(session:)` stores the token. `Settings.currentAirline` is nil without a token, so users updating from an older version sign in once more. A 401, or a 404 on the airline itself, ends the session (`RemoteService.isSessionExpired`); being offline doesn't.

Status codes: 401 invalid identity token, 403 app too old for this airline, 503 Apple unreachable.

**FlyFun sign-in** (server side of issue #22; off until `FLYFUN_SIGNIN`, 404 while off):

```
POST airline/flyfun
{ "ticket": "<from FlyFun POST /auth/app-ticket {app: boarding}, 60 s, single use>",
  "airline_name": "My Airline" }              // optional, as above
-> airline fields + "token": "ffb_..."        // apple_identifier is "" for an airline made here

POST airline/{airlineIdentifier}/link         // Bearer: an ffb_ token under 10 minutes old
{ "ticket": "<a new FlyFun ticket>" }
-> airline fields                              // the current token keeps working

POST airline/unlink                            // no Bearer: the Apple id says which airline
{ "identity_token": "...", "nonce": "..." }    // as airline/create
-> airline fields + "token": "ffb_..."         // every earlier token of the airline has ended
```

Status codes: 401 bad, expired, reused or other-app ticket; 403 the token is older: sign in with Apple (`airline/create`), then link with the new one (link); 404 no linked airline for this Apple id (unlink); 409 airline or account linked elsewhere (link); 429 too many tries; 503 FlyFun unreachable or refusing for its own reasons. App side: get the ticket through the FlyFun session, but send it, and every call to this server, through a `URLSession` that is **not** flyfun-common's `RollingBearerSession` (it adds the FlyFun Bearer to every host). A linked airline's tokens end after 90 days, or within an hour of the FlyFun user being deleted, suspended or logged out everywhere: on 401, ask FlyFun for a new ticket and sign in again.

**Legacy** (app versions up to 3.0): the token is the `apple_identifier` itself, also sent alone to `airline/create`. It stops working for an airline at its first verified sign-in, and for all after `LEGACY_AUTH_UNTIL`. See `server/AUTH_EXPLANATION.md`.

### Per-Endpoint Auth

| Endpoint | Auth | iOS Behavior |
|----------|------|-------------|
| `POST airline/create` | **None** (identity token in the body) | `requireAirline: false` — no Authorization header |
| `POST airline/flyfun` | **None** (FlyFun ticket in the body) | No Authorization header, and never the FlyFun one |
| `POST airline/{id}/link` | Bearer `ffb_`, recent, + ticket in the body | |
| `POST airline/unlink` | **None** (identity token in the body) | No Authorization header |
| `GET airline/{id}` | Bearer | Sends `airline.authorizationBearer` |
| All `aircraft/*`, `passenger/*`, `flight/*`, `ticket/*` | Bearer | Sends `airline.authorizationBearer` |
| `GET boardingpass/{ticket_id}` (public) | **None** | N/A (opened in browser) |
| `GET /pages/yourBoardingPass/{id}` | **None** | Opened in Safari/WebView |

**Critical**: `airline/create` must NOT require a Bearer token: the app has none before signing in.

## JSON Serialization

### Field Naming

Server uses camelCase aliases matching PHP's original JSON output:

| Python Field | JSON Key | iOS Property |
|-------------|----------|-------------|
| `airline_name` | `airlineName` | `airlineName` |
| `apple_identifier` | `appleIdentifier` | `appleIdentifier` |
| `flight_number` | `flightNumber` | `flightNumber` |
| `seat_number` | `seatNumber` | `seatNumber` |
| `scheduled_departure_date` | `scheduledDepartureDate` | `scheduledDepartureDate` |
| `formatted_name` | `formattedName` | `formattedName` |
| `aircraft_id` | `aircraft_id` | `aircraft_id` |
| `airline_id` | `airline_id` | `airlineId` |

### Exclude Defaults

Server's `BaseJsonModel.to_json()` excludes fields matching their defaults (`exclude_defaults=True`). This matches PHP's `JsonHelper::toJson()`. iOS must handle optional/missing fields.

### Encoder/Decoder

```swift
// iOS
static let decoder: JSONDecoder = {
    let rv = JSONDecoder()
    rv.dateDecodingStrategy = .iso8601
    return rv
}()

static let encoder: JSONEncoder = {
    let rv = JSONEncoder()
    rv.dateEncodingStrategy = .iso8601
    return rv
}()
```

## Date Formats

### Requirements

iOS uses `.iso8601` date decoding, which **requires** a timezone suffix. All dates from the server must include timezone info.

### Server Rules

1. **Model serialization** (`BaseJsonModel.json_encoders`): Appends `+00:00` to naive datetimes
2. **Stats dates** (routers): Use `_format_iso8601()` helper on `last` fields from MySQL JOINs
3. **Flight dates**: `scheduledDepartureDate` stored as ISO string in `json_data`

```python
# Helper used in routers (passenger.py, aircraft.py, flight.py)
def _format_iso8601(dt: datetime | None) -> str | None:
    if dt is None:
        return None
    return dt.isoformat() + "+00:00" if dt.tzinfo is None else dt.isoformat()
```

### Format Examples

```
Good:  "2024-06-19T08:00:00+00:00"  ← iOS can decode
Bad:   "2024-06-19T08:00:00"         ← iOS rejects (no timezone)
```

## API Endpoints (iOS → Server)

### Airline

```
POST  airline/create                              → Airline + token
POST  airline/flyfun                              → Airline + token (FlyFun ticket)
POST  airline/{airlineIdentifier}/link             → Airline (link to FlyFun)
POST  airline/{airlineIdentifier}                  → Airline (rename)
DELETE airline/{airlineIdentifier}/token            → Bool (sign out)
GET   airline/{airlineIdentifier}                  → Airline
GET   airline/{airlineIdentifier}/keys             → Airline.Keys
DELETE airline/{airlineIdentifier}                  → Bool
GET   airline/{airlineIdentifier}/settings         → Airline.Settings
POST  airline/{airlineIdentifier}/settings         → Airline.Settings
```

### Aircraft

```
POST  airline/{id}/aircraft/create                 → Aircraft
GET   airline/{id}/aircraft/list                   → [Aircraft]
GET   airline/{id}/aircraft/{aircraftId}            → Aircraft
GET   airline/{id}/aircraft/{aircraftId}/flights    → [Flight]
DELETE airline/{id}/aircraft/{aircraftId}            → Bool
```

### Passenger

```
POST  airline/{id}/passenger/create                → Passenger
GET   airline/{id}/passenger/list                  → [Passenger]
GET   airline/{id}/passenger/{passengerId}          → Passenger
GET   airline/{id}/passenger/{passengerId}/tickets  → [Ticket]
```

### Flight

```
POST  airline/{id}/flight/plan/{aircraftId}        → Flight
POST  airline/{id}/flight/amend/{flightId}         → Flight
GET   airline/{id}/flight/list                     → [Flight]
GET   airline/{id}/flight/{flightId}               → Flight
GET   airline/{id}/flight/{flightId}/tickets       → [Ticket]
POST  airline/{id}/flight/check/{flightId}         → Flight
DELETE airline/{id}/flight/{flightId}               → Bool
```

### Ticket

```
POST  airline/{id}/ticket/issue/{flightId}/{passengerId} → Ticket
GET   airline/{id}/ticket/list                           → [Ticket]
GET   airline/{id}/ticket/{ticketId}                     → Ticket
POST  airline/{id}/ticket/verify                         → Ticket
DELETE airline/{id}/ticket/{ticketId}                     → Bool
```

## Boarding Pass Sharing

### Flow

1. iOS creates a share URL: `{pagesUrl}/yourBoardingPass/{ticketIdentifier}`
2. Recipient opens URL in Safari
3. Server renders HTML page with boarding pass card, QR code, and "Add to Apple Wallet" button
4. "Add to Wallet" button links to: `{apiPrefix}/boardingpass/{ticketIdentifier}`
5. Server generates PKPass file and returns it as `application/vnd.apple.pkpass`

### URL Patterns

```
# Boarding pass HTML page (path-based, used by iOS)
GET /pages/yourBoardingPass/{ticket_identifier}?lang=fr

# Boarding pass HTML page (query-param, legacy)
GET /pages/yourBoardingPass?ticket={ticket_identifier}&lang=fr

# PKPass download (public, no auth)
GET /api/v1/boardingpass/{ticket_identifier}

# PKPass download (authenticated, airline-scoped)
GET /api/v1/airline/{id}/boardingpass/{ticket_identifier}
```

### iOS URL Construction (`Ticket.swift`)

```swift
var disclaimerUrl: URL {
    URL(string: "yourBoardingPass/\(identifier)", relativeTo: Secrets.shared.flyfunPagesUrl)!
}

var downloadPassUrl: URL {
    URL(string: "boardingPass/\(identifier)", relativeTo: Secrets.shared.flyfunApiUrl)!
}
```

## Objects Inside Objects

A ticket contains its flight and passenger, and a flight its aircraft, each with its own `*_id` and `*_identifier`. The app needs them: it edits a ticket by posting to `ticket/issue/{flight}/{passenger}` with the identifiers found inside the ticket, and gives up without a request if they are missing. `BaseJsonModel.to_json()` takes care of it at every level.

An empty `customLabelValue` means no label on that ticket. Left out, it is `"1"`.

## Stats Format

List endpoints (`aircraft/list`, `passenger/list`, `flight/list`) include stats from related tables:

```json
{
    "stats": [
        {
            "table": "Flights",
            "count": 3,
            "last": "2024-06-19T08:00:00+00:00"
        }
    ]
}
```

The `last` field is a datetime that MUST include timezone (see Date Formats above).

## Ticket Signature

QR codes on boarding passes contain a signed ticket payload:

```json
{
    "ticket": "{ticket_identifier}",
    "signatureDigest": {
        "hash": "SHA256(SECRET + ticket_identifier)",
        "signature": "RSA_SIGN(ticket_identifier)",
        "publicKey": "base64_encoded_public_key"
    }
}
```

Verification via `POST ticket/verify` checks both the hash (using shared SECRET) and RSA signature (using stored public key).

## Checking the Contract

`serverContractTests` (app tests) makes every call of `RemoteService` to a local server. Skipped unless asked for:

1. Point `flyfun_base_url_simulator` in `secrets.json` to the local server, e.g. `https://localhost.ro-z.me:8443`.
2. In `server/`: `uvicorn app.main:app --port 8443 --ssl-certfile ... --ssl-keyfile ...`
3. From the root of the checkout, on the owner's Mac:

   ```bash
   TEST_RUNNER_FFB_CONTRACT=1 jobq xcode --erase -project app/flyfunboarding.xcodeproj -scheme flyfunboarding \
     -destination 'platform=iOS Simulator,name=iPhone 17' \
     -only-testing:flyfunboardingTests/serverContractTests test
   ```

   Then `jobq wait <job>`. Elsewhere: `xcodebuild` with the same arguments, without `--erase`, on a simulator where the app isn't signed in.

It must say **1 passed**. The test skips itself when the app is signed in on the simulator, so as not to replace that account, and a run where everything is skipped still counts as passed. `--erase` empties the job's simulator first: uninstalling the app isn't enough, as the sign-in stays in the keychain.

It creates an airline with the legacy sign-in and deletes it at the end, so `LEGACY_AUTH_UNTIL` must be empty or in the future on that server. For the two FlyFun calls it sends a made-up ticket and checks the refusal: a real one needs weather.
