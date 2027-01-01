# iOS app

Notes for agents working in `app/`. The 4.0 rewrite (issue #23) lands in several PRs
(project, packages, service, screens); each section below says what is true on `main` now.

## Project

- One app target `flyfunboarding` and its unit tests `flyfunboardingTests`, in
  `app/flyfunboarding.xcodeproj` (scheme `flyfunboarding`). The unreleased second app
  `flyfunairports` was removed in 4.0: it is in git history before #23 if ever needed.
- **Synchronized folders** (Xcode 16 format, `objectVersion = 77`): `app/flyfunboarding/` is the
  app's folder and `app/flyfunboardingTests/` the tests'. Every file in them is compiled or
  copied into that target. Adding, moving or deleting a file needs no `project.pbxproj` edit;
  subfolders are free to reorganise.
- **What the folder leaves out** is the exception set `Exceptions for "flyfunboarding" folder`
  in `project.pbxproj`: `Info.plist` (the target's `INFOPLIST_FILE`), the entitlements (its
  `CODE_SIGN_ENTITLEMENTS`), `secrets.sample.json`, and in `python/` the tooling and inputs that
  build `airports.db` and fetch the time zones (`Makefile`, `README.md`, `airports.py`,
  `.gitignore`, the gitignored `airports.csv` and `runways.csv`, `combined-shapefile.prj`).
  Of what the Makefile creates, only `python/airports.db` and the `.shp`, `.shx`, `.dbf` time
  zone files ship. A new file
  that must not ship goes in the set, or outside the folder.
- Resources in subfolders are expected to be copied flat into the bundle, as with groups
  before: the code finds `airports.db`, `combined-shapefile.*` and `secrets.json` at the bundle
  root. *Not yet checked on a built app (PR #29's Mac checklist).*
- **`PrivacyInfo.xcprivacy`** (the privacy manifest) ships because it is in the app folder. It
  declares what `app/appstore/privacy-label.md` answers, and the required-reason APIs of the
  app and of its packages, none of which has a manifest of its own.
- **Gitignored files the build creates.** The run-script phases create `secrets.json` (from
  `secrets.sample.json`) and an empty `airports.db` when missing. A synchronized folder lists
  its files when the build starts, so in a fresh checkout they are only copied from the
  second build, and so would an archive made from one. `/release-ios` therefore checks the
  archived app itself (`scripts/check_app_resources.py --app`), not only the checkout.
- The test signature fixtures (`sample_keys.json`, `sample_validate_*.json`) live in the test
  folder; `samples/test_signature.json` (gitignored) too. The app's `Preview Content` keeps
  the preview samples, which are development assets and stay out of release builds.

## Packages

Pinned in `Package.resolved`; `rzflight` and `rzutils` follow their default branch, so an
update is a new pin (Xcode: File > Packages > Update to Latest), reviewed like code.

| Package | For |
|---|---|
| `rzutils` (RZUtils, RZUtilsSwift, RZUtilsSwiftUI, RZData) | settings storage (`@UserStorage`, keychain), logging |
| `rzflight` (RZFlight, with FMDB, KDTree) | airports from `airports.db`, nearest airport |
| `rzexternal` (RZExternalUniversal) | `RZShapeFile`, the time zone of an airport from `python/timezones/`. Kept: rzflight has no time zone lookup |
| `flyfun-common` (FlyFunCommon, FlyFunFlight), **exactly 0.6.22** | FlyFun sign-in and app tickets; the departure field and the weather import (#24). Needs iOS 18.6, the app's target. It asks for rzflight by version (from 0.27.0); the app's own `main` pin wins, and Xcode resolves the two together |
| `CodeScanner` | the ticket scanner |

- `SwiftUIKit` was dropped in 4.0: its only use was the contact picker, now
  `Source/ContactPicker.swift` (an empty view controller that presents
  `CNContactPickerViewController`, which shows nothing as a SwiftUI sheet's content).
- The keychain workaround in `Settings.signedIn` (delete before writing the access token) went
  with rzutils `26465b7`, which fixed in-place keychain updates.
- **FlyFun's session must not reach the boarding server.** flyfun-common's
  `RollingBearerSession` adds the FlyFun Bearer token to every request, whatever the host, so
  `RemoteService` keeps its own `URLSession` (flyfun-common `designs/app-ticket.md`, "What the
  app must do").

## Server calls

All in `Source/RemoteService.swift`, one `async throws` method per endpoint
(`designs/ios-server-contract.md` has the routes and JSON).

- **Errors**: every failure throws a `RemoteError` (`notSignedIn`, `invalidRequest`,
  `unreachable`, `sessionExpired`, `server(status:)`, `unexpectedResponse`) whose
  `localizedDescription` is for the user. Nothing returns nil or false on failure any more.
- **Showing them**: callers wrap a call in `ErrorReporter.run { ... }`, which runs the block on
  the main actor (so it can update the UI after `await`, no `DispatchQueue.main`) and gives a
  thrown error to `ErrorReporter.shared`; `MainView` shows it as one alert. A screen that has its
  own failure state (sign in, ticket scan) catches the error itself. The scanner shows "Invalid
  ticket" only when `ticket/verify` refuses it (400, 403, 404, 422); otherwise it says why, and
  doesn't retry the same code until another one is scanned.
- **Messages** come from the String Catalog (see Localisation), in English and French.
- **Session expiry** stays in RemoteService: a 401, or a 404 on the airline itself, for a
  request sent with the current token clears the token (`isSessionExpired`) and throws
  `sessionExpired`; `AccountModel` then shows the sign in screen.
- **Injected**: `RemoteService(baseUrl:store:session:)`. `store` is a `RemoteSessionStore`:
  the app's `AccountModel`, which keeps the values in `Settings` (see State and environment);
  `session` is the service's own `URLSession`, never `.shared` (see Packages).
- **Tests**: `RemoteServiceTests` runs each call against `FakeServer`, a `URLProtocol` on an
  ephemeral session that answers by "METHOD /path" and records the request, with a
  `MemoryStore` instead of the keychain. They check method, path, Bearer header, body keys,
  decoding, and each `RemoteError`. `serverContractTests` makes the same calls on a real local
  server (opt-in, `FFB_CONTRACT`).

## FlyFun sign-in (#24)

`Source/FlyFun/`. The rule: the FlyFun login goes to FlyFun only, the boarding server only
ever gets 60-second tickets (`server-architecture.md`, "FlyFun sign-in").

- **`FlyFunAccount`** (`@Observable`, in the environment): a session on the **weather** server
  (`Secrets.flyfunWeatherUrl`, default `https://weather.flyfun.aero`), the one FlyFun Weather
  and Forms use, in `KeychainBearerTokenStore` (service `net.ro-z.flyfunboarding.flyfun`, this
  device only). Apple and Google (both on weather's web sign-in, back through the
  `flyfunboarding://` scheme in `Info.plist`, allowed by flyfun-common from 0.6.22) and the
  email code. Its `RollingBearerSession` is used for weather URLs only: tickets now, flight
  import later. A 401 from weather clears the FlyFun token only; the airline's session goes
  on until the boarding server refuses it.
- **`FlyFunSignIn`**: ticket → `airline/flyfun`, the session not started until it decides.
  Same airline as the device's, or none on the device: started. Another one (a 3.x install):
  with the device's old `ffb_` token, `oldAirlineToConnect`: **the user is asked** ("Connect" or
  "Start fresh"), because the token proves the airline, not that it belongs to whoever signed in
  (a phone handed over). "Connect" calls `airline/{old}/link` with a new ticket, and the old
  airline goes on with its old token (the server deletes the new, empty one). The old token is
  never dropped before the link worked. No token (3.0) or a refused one: `oldAirlineNeedsApple`,
  the screen offers Sign in with Apple (today's `airline/create`, then `linkCurrentAirline`)
  or "Start fresh". 409: `oldAirlineLinkedElsewhere`, same two choices.
- **Connecting takes Apple once**: the server links only with a token of the last 10 minutes, so
  with the device's own it answers 403 (`needsApple`) and the screen asks for Sign in with Apple.
  An Apple FlyFun account never gets there: the server finds its airline by the Apple id.
- **A 401 or 404 on `link` is ambiguous**: 401 is a bad ticket or a bad token, 404 is
  FLYFUN_SIGNIN off or the airline gone. `link` doesn't expire the session on it; it asks the
  airline itself (`GET airline/{id}` with that token) and forgets the token only if that is
  refused too (`oldTokenRefused`), otherwise `ticketRefused` or `notAvailable` and nothing
  changes.
- **Sign in with Apple stays one tap away** on the FlyFun step ("Sign in with Apple
  instead"): FlyFun sign-in itself can fail before weather accepts this app's
  callback scheme, and that must not lock anyone out.
- `RemoteService.ownSession()` keeps no cookies: the FlyFun cookie's domain covers this server.
- The app's own Apple nonce is `BoardingAppleNonce`: FlyFunCommon has an `AppleSignInNonce`,
  and `FlyFunCommon.X` can't name it (the module has an enum `FlyFunCommon`).
- **Server or weather without FlyFun sign-in** (404 on `airline/flyfun` or on the ticket):
  `notAvailable`, and the sign in screen falls back to Sign in with Apple alone, as in 3.1. So
  the app works against today's production server.
- **Already signed in from 3.1** (an Apple airline with a valid token): nothing forces FlyFun;
  the account screen offers to connect (`linkCurrentAirline`), with the same Apple step
  (`AppleConfirmView`). Once connected, an airline with an Apple id can be disconnected there
  (`airline/unlink`): every other device signs in again. Both refuse another Apple id than the
  airline's before sending anything. `Settings.flyfunLinkedAirline`
  remembers which airline is known linked on this device (`AccountModel.isLinkedToFlyFun`).
- **The airline's session ended** (90 days, FlyFun logout-all) while FlyFun is still signed in:
  the sign in screen gets a new ticket and signs in once, without asking. Only when the device
  had an airline (`isReturning`): signing in can make a new one, and the FlyFun token outlives a
  reinstall in the keychain, so otherwise it takes a tap on "Continue".
- **The message after an update** (#25), `WelcomeView`: once, never to a new user.
  `AccountModel.checkWelcome`, when `MainView` appears and before anyone can sign in: an airline
  identifier on the device is an update, none is a new user, marked as "seen" at once so that
  their next launch isn't taken for an update. `Settings.flyfunWelcomeSeen` is in the keychain
  like the identifier, so a reinstall keeps both or none. A connected airline is marked too. A
  3.1 session (signed in) gets another text: connect in Account and Settings. It replaces the
  screens rather than covering them, so nothing loads, signs in or raises an alert under it.
  Someone who signed out before updating has no identifier left and counts as new.
- **"Delete FlyFun account"** (#25), `DeleteFlyFunAccountView`, shown while signed in to FlyFun:
  the account of all the FlyFun apps, apart from "Delete Airline" (boarding data only).
  `FlyFunAccount.deleteAccount` signs out only after a 204. flyfun-common gives the same error for
  every other answer, an ended session included, so the message suggests signing in again.
  Afterwards the airline is signed out too if it is connected; the boarding server deletes it
  by itself (`server-architecture.md`), one that isn't connected goes on. The app only knows of a
  connection made or seen on this device (the server doesn't say), hence "unless you connected
  it on another device". What goes: Weather's data (its reports to other pilots stay, without the
  name) and Forms' usage records; Forms' people and documents are never on its server, so the
  text says they stay. The confirmation must follow
  `_on_delete_user` in flyfun-weather (`src/weatherbrief/api/app.py`, read at `d397c49c`) and what
  flyfun-forms keeps (its `PRIVACY.md`, at `8ed97dd`).
- A FlyFun airline has `""` as Apple id: `AccountModel.validateCredential` doesn't ask Apple
  about it, and `Settings.signedIn` compares the airline identifier too before keeping the
  public key.
- The airline's `ffb_` token is now written `AfterFirstUnlockThisDeviceOnly`; an older item is
  still read (the query has no accessibility) and moves at its next write.
- **Tests**: `FlyFunSignInTests`, against `FakeServer` answering for both hosts, check every
  path above and, after each test, that no request to the boarding host carries the FlyFun
  token or a cookie, and that a ticket travels only in the body of `airline/flyfun` or `link`.
  `FlyFunAccountDeletionTests` registers `FakeServer` for `URLSession.shared` too, which
  flyfun-common uses for the deletion. **Never test a deletion against production.**

## Starting a new flight (#24)

As flyfun-forms' `designs/flight-import.md`: every source gives one `FlightDraft`
(`Source/Import/FlightDraft.swift`) and `FlightViewModel.apply(_:fleet:)` is the only place that
writes one into the form. The flight list has "Import" next to "Add", as the passenger list: the
source is picked there and the form opens filled in (`FlightEditView(draft:)`); cancelling stays
on the list, a clipboard without a plan shows an alert. The sources:

| Source | How |
|---|---|
| FlyFun Weather | FlyFunFlight's `WeatherFlightPickerView` with `FlyFunAccount.session`, then `exportFlight` (a `FlightExchange`). Disabled while not signed in to FlyFun. A 401 from weather signs the app out of FlyFun only |
| Flight plan on the clipboard | RZFlight's `ICAOFlightPlanParser`. `hasStrings` on appear; the text is read only when the user picks it. A plan without a usable time keeps the form's |
| A previous flight | Same airports and aircraft, re-dated by forms' rule (`FlightRedate`): same time of day in the origin's zone (UTC if unknown), today if still ahead, else tomorrow |
| By hand | The form as before |

- What a draft lacks (time, registration) keeps what the form has; gate and flight number are
  never touched. Once a draft is in, the nearest-airport guess no longer overwrites it.
- **Aircraft**: the form fills at once, then the fleet is read
  (`FlightViewModel.matchAircraft(in:)`); registrations match ignoring case, spaces and
  dashes (`AircraftMatch`). No match gives a new `Aircraft` without identifier, registered by
  `FlightEditView.scheduleOrAmend` just before the flight, not at the import, and only
  after reading the fleet again: the server would add a second one. One without a
  registration isn't registered (the server refuses the flight, as before).
- **An airport `AirportLookup` doesn't know** is named at the top of the form until the user picks
  another (`FlightViewModel.stillMissingAirports`).
- Moving `FlightRedate` into FlyFunFlight for both apps is a follow-up.
- **Tests**: `FlightImportTests` (each source, the aircraft match, the re-dating with DST).

## Passengers from a people CSV (#24)

Besides Contacts, the passenger list imports the people CSV that flyfun-forms exports (header
row, `First Name` and `Last Name` required, any order, any case). **Only those two columns are
read**: `PassengerCSV.rows(of:keepingColumns:)` skips the characters of every other column as
it parses, so dates of birth, nationalities and document numbers never become a value that
could be kept, sent or logged. Forms writes one row per document, so each person is read once.
`PassengerImportView` previews who is added and who is skipped (same name ignoring case and
spaces, against the passengers' `formattedName`); each is then sent as a passenger without a
contact, as one typed by hand. **At most 100 new people at once** (`maxNewPassengers`): a file
with more is refused whole. Tests: `PassengerImportTests`.

## State and environment

- **Models are `@Observable`** (Observation, iOS 17+), held by views in `@State`; no
  `ObservableObject`, `@Published` or `@StateObject` left. `@State` runs a model's initializer
  on every update of the view that creates it (it keeps only the first instance), so a model's
  `init` does no work: screens start loading in `.onAppear`/`.task` (`AirlineViewModel.load`,
  `PassengerViewModel.sync`, `MatchedAirport.start`, `FlightViewModel.suggestNearestAirport`).
- **The environment** carries what screens share. `FlyFunBoardingApp` creates them once:
  `AccountModel` (sign-in status, and the service's session store), `FlyFunAccount`, `DataChanges`,
  `ErrorReporter`, `\.remoteService` (its own `RemoteService`) and `\.airportLookup`. Views
  read them with `@Environment`, and pass `remote` or `lookup` to the model methods that need
  them; no view uses `RemoteService.shared`, `Settings.shared` or `AirportLookup.shared`.
  `.previewEnvironment()` adds them to a preview. `.shared` instances remain for tests,
  previews and the environment's defaults; `ErrorReporter.run` reports to `ErrorReporter.shared`,
  the instance in the environment.
- **No NotificationCenter.** Sign in, sign out, an expired session and deleting the airline
  go through `AccountModel` (the store), whose `status` `MainView` switches on. An edit screen
  calls `DataChanges.flightsChanged()` (and `aircraft`, `tickets`) after the server accepts a
  change; the lists watch the counter with `.onChange` and load again. Pickers return their
  choice in a closure (`AirportPicker(search:onPick:)`, `AircraftPicker(search:onPick:)`), and
  `AirportField` looks up the airport's name with `.task(id: icao)`, so a swap of origin and
  destination shows at once.
- The airports picked are remembered for the next flight by `FlightViewModel`
  (`Settings.notice(lastAirportIdent:)`), no longer by the field.

## Airports and time zones

`AirportLookup` (an actor, `AirportLookup.shared`) is the one offline lookup: airports from the
bundled `airports.db` (rzflight's `KnownAirports` for nearest and search) and time zones from
the bundled `combined-shapefile` (rzexternal's `RZShapeFile`). Loading takes a few seconds, so
the app starts it in `FlyFunBoardingApp.init`, and every call waits until it is done: an early
lookup answers late, not wrong. Without the files (tests, CI stand-ins) every call answers nil
or empty.

- **Time zones are set when a flight is sent**: `FlightEditView` calls
  `withTimeZones(flight)` before `scheduleFlight`/`amendFlight`. Changing an airport's code
  only forgets its old time zone (`Flight.ICAO.icao` `didSet`), so a flight never goes out with
  the time zone of the airport it had before. An airport the lookup doesn't know keeps the zone
  it has: none if its code was changed (as before). A save in the first seconds after launch
  waits for the files to load. Nothing shows an unsaved flight's local times.
- **`airports.db`** is the airports and runways of flyfun-apps' `data/nav.db`
  (`python/airports.py`): Europe, North America and the Caribbean, about 8,900 airports.
  rzflight reads the `icao_code` column and finds nothing, without an error, in a file that
  lacks it; `scripts/check_app_resources.py` and `AirportLookupTests.testRealData` (skipped
  without the real files, so in CI) catch that. A flight saved by an older version with an
  airport outside that region keeps its code and time zone, also when it is amended.
- **The departure is entered with FlyFunFlight's `FlightDateTimeField`** (#24): it edits the
  instant, opens in the origin's zone (from this lookup, `.task(id:)` on the two codes) and
  offers UTC and the destination's zone. It adopts the zone only once, so `.id(originZoneId)`
  starts it again when the origin's zone changes (an import, the swap button). Before 4.0 the date was entered in the phone's zone
  while the pass shows the origin's.
- Nothing else opens `airports.db` or the shape file: no `FlyFunBoardingApp.db`, `worker`
  queue, `Airport.find` or `TimeZone.find` any more.

## Localisation

`app/flyfunboarding/Localizable.xcstrings` is the String Catalog, source language English, with
French. It replaces the two `Localizable.strings`, which held no string. Code uses string
literals in SwiftUI views (`Text("...")` is a key) and `String(localized:)` elsewhere, never
`NSLocalizedString`. `standardNavigationBarTitle` takes a `LocalizedStringKey` so its titles are
keys too. Xcode adds a key it finds in the code to the catalog when the project is built in the
IDE; a key missing from the catalog shows in English. Strings with an interpolation have
`%lld`/`%@` keys (`The server refused the request (error %lld).`).

## CI

`ios-build.yml`, on every push to a `claude/**` branch touching `app/` outside
`app/appstore/`: builds the app and its tests (`build-for-testing`), and runs nothing. It is the compile check for cloud agents,
who have no Xcode. `ios-nightly.yml` runs the unit tests on main once a night when main has
changed: builds, then runs them on an iPhone simulator, unsigned (`test-without-building`), and
fails on a count of zero. The contract test is skipped there. Both used to be one workflow on
every push to every branch; on 2026-12-30 it was split to cut the wait for macOS runners.
Before the build it creates `secrets.json` from the sample (a synchronized folder only copies
files that exist when the build starts) and empty time zone files. `signatureTests` uses
`signature_fixture.json`, an invented key pair whose private key was discarded.
