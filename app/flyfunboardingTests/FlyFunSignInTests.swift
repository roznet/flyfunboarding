//  MIT License
//
//  Created on 30/12/2026 for flyfunboardingTests
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import XCTest
import FlyFunCommon
@testable import flyfunboarding

/// FlyFun sign-in (issue #24) against `FakeServer`, which answers for weather
/// (`https://weather.test`) and the boarding server (`https://boarding.test`) and records
/// every request. Every test ends by checking that the FlyFun login never reached the
/// boarding server, and that a ticket only travels in the body of the two calls made for it.
@MainActor
final class FlyFunSignInTests : XCTestCase {
    static let weather = URL(string: "https://weather.test/")!
    static let flyfunToken = "flyfun-jwt-test"
    static let ticket = "tkt-test-0001"

    var store = MemoryStore()
    var remote : RemoteService!
    var flyfun : FlyFunAccount!
    var signIn : FlyFunSignIn { FlyFunSignIn(flyfun: flyfun, remote: remote) }

    override func setUp() async throws {
        FakeServer.reset()
        store = MemoryStore()
        remote = RemoteService(baseUrl: FakeServer.base, store: store, session: FakeServer.session)
        flyfun = FlyFunAccount(weatherUrl: Self.weather,
                               tokenStore: InMemoryBearerTokenStore(initialToken: Self.flyfunToken),
                               urlSession: FakeServer.session)
        FakeServer.answer("POST /auth/app-ticket", json: Data("{\"ticket\": \"\(Self.ticket)\", \"expires_in\": 60}".utf8))
    }

    override func tearDown() async throws {
        checkFlyFunStaysOnWeather()
    }

    // MARK: - helpers

    func airline(_ identifier : String, apple : String = "") -> Airline {
        return Airline(airlineName: "Test Air", appleIdentifier: apple, airlineId: 7, airlineIdentifier: identifier)
    }
    func answerFlyFun(_ identifier : String, token : String = "ffb_flyfun") throws {
        try FakeServer.answer("POST /airline/flyfun", with: Airline.Session(airline: airline(identifier), token: token))
    }
    func requests(_ path : String) -> [(request: URLRequest, body: Data?)] {
        return FakeServer.requests.filter { $0.request.url?.path.hasSuffix(path) == true }
    }
    func json(_ body : Data?) -> [String:Any]? {
        guard let body else { return nil }
        return try? JSONSerialization.jsonObject(with: body) as? [String:Any]
    }

    /// The rule of the issue: the FlyFun login goes to FlyFun only. A ticket goes only in the
    /// body of airline/flyfun or airline/{id}/link, never in a URL or a header.
    func checkFlyFunStaysOnWeather(line : UInt = #line) {
        for (request, body) in FakeServer.requests {
            let url = request.url!.absoluteString
            let headers = (request.allHTTPHeaderFields ?? [:]).map { "\($0.key): \($0.value)" }.joined(separator: "\n")
            XCTAssertFalse(url.contains(Self.ticket), "ticket in a URL: \(url)", line: line)
            XCTAssertFalse(headers.contains(Self.ticket), "ticket in a header of \(url)", line: line)
            if request.url?.host == "boarding.test" {
                XCTAssertFalse(headers.contains(Self.flyfunToken), "FlyFun token sent to boarding: \(url)", line: line)
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"), "cookie sent to boarding: \(url)", line: line)
                let bodyText = body.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                XCTAssertFalse(bodyText.contains(Self.flyfunToken), "FlyFun token in a body to boarding: \(url)", line: line)
                if bodyText.contains(Self.ticket) {
                    let path = request.url!.path
                    XCTAssertTrue(path.hasSuffix("/airline/flyfun") || path.hasSuffix("/link"),
                                  "ticket sent to \(path)", line: line)
                }
            } else {
                XCTAssertEqual(request.url?.host, "weather.test", line: line)
                XCTAssertEqual(request.url?.path, "/auth/app-ticket", "only tickets are asked from weather", line: line)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(Self.flyfunToken)", line: line)
            }
        }
    }

    // MARK: - New user, or the airline found

    func testNewUserGetsTheAirlineFlyFunMade() async throws {
        store.currentAirline = nil
        store.token = nil
        try answerFlyFun("new1", token: "ffb_new")

        let outcome = try await signIn.signIn(device: DeviceAirline(airlineIdentifier: nil, token: nil), airlineName: "Test Air")

        guard case .signedIn(let signedIn) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(signedIn.airlineIdentifier, "new1")
        XCTAssertEqual(store.token, "ffb_new")
        let sent = requests("/airline/flyfun")
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(json(sent.first?.body)?["ticket"] as? String, Self.ticket)
        XCTAssertEqual(json(sent.first?.body)?["airline_name"] as? String, "Test Air")
        XCTAssertNil(sent.first?.request.value(forHTTPHeaderField: "Authorization"), "no Authorization on airline/flyfun")
        XCTAssertTrue(requests("/link").isEmpty)
    }

    func testTheAirlineOfThisDeviceIsFound() async throws {
        // a FlyFun Apple account finds its Apple airline, or the airline is already linked
        try answerFlyFun("air1", token: "ffb_fresh")
        let outcome = try await signIn.signIn(device: DeviceAirline(airlineIdentifier: "air1", token: nil))
        guard case .signedIn = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(store.token, "ffb_fresh")
        XCTAssertTrue(requests("/link").isEmpty)
    }

    // MARK: - Updating from 3.1: a token for the old airline

    /// Signs in, then says yes to connecting the old airline
    func signInAndConnect() async throws -> FlyFunSignIn.Outcome {
        let device = DeviceAirline(airlineIdentifier: "old1", token: "ffb_old")
        let outcome = try await signIn.signIn(device: device)
        guard case .oldAirlineToConnect(let found) = outcome else {
            XCTFail("\(outcome)")
            return outcome
        }
        return try await signIn.connectOldAirline(device: device, found: found)
    }

    /// The token proves the airline, not who signs in to FlyFun: nothing is linked unasked
    func testOldAirlineIsNotLinkedWithoutAsking() async throws {
        store.currentAirline = airline("old1", apple: "001234.test.1234")
        store.token = "ffb_old"
        try answerFlyFun("new1", token: "ffb_new")

        let outcome = try await signIn.signIn(device: DeviceAirline(airlineIdentifier: "old1", token: "ffb_old"))

        guard case .oldAirlineToConnect(let found) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(found.airline.airlineIdentifier, "new1")
        XCTAssertTrue(requests("/link").isEmpty)
        XCTAssertEqual(store.token, "ffb_old")
        XCTAssertEqual(store.currentAirline?.airlineIdentifier, "old1")
    }

    func testOldAirlineIsLinkedWithItsToken() async throws {
        store.currentAirline = airline("old1", apple: "001234.test.1234")
        store.token = "ffb_old"
        try answerFlyFun("new1", token: "ffb_new")
        try FakeServer.answer("POST /airline/old1/link", with: airline("old1", apple: "001234.test.1234"))

        let outcome = try await signInAndConnect()

        guard case .signedIn(let signedIn) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(signedIn.airlineIdentifier, "old1")
        XCTAssertEqual(store.token, "ffb_old", "the old token is the session; the new airline's token is dropped")
        let link = requests("/airline/old1/link")
        XCTAssertEqual(link.count, 1)
        XCTAssertEqual(link.first?.request.value(forHTTPHeaderField: "Authorization"), "Bearer ffb_old")
        XCTAssertEqual(json(link.first?.body)?["ticket"] as? String, Self.ticket)
        XCTAssertEqual(requests("/auth/app-ticket").count, 2, "one ticket per call, each used once")
    }

    /// The server links only with a token of the last minutes: the device's is older
    func testConnectingAsksForAppleOnce() async throws {
        store.currentAirline = airline("old1", apple: "001234.test.1234")
        store.token = "ffb_old"
        try answerFlyFun("new1", token: "ffb_new")
        FakeServer.answer("POST /airline/old1/link", 403, json: Data("{\"detail\": \"sign in again\"}".utf8))

        let outcome = try await signInAndConnect()

        guard case .oldAirlineNeedsApple(let found) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(found.airline.airlineIdentifier, "new1")
        XCTAssertEqual(store.token, "ffb_old", "nothing changed yet")
        XCTAssertFalse(store.expired)
    }

    // MARK: - The account screen, with Sign in with Apple

    func proof(_ user : String) -> AppleProof {
        return AppleProof(user: user, identityToken: "apple-identity", nonce: BoardingAppleNonce(raw: "raw-nonce-0123456789"))
    }

    func testConnectWithApple() async throws {
        let old = airline("old1", apple: "001234.test.1234")
        store.currentAirline = old
        store.token = "ffb_old"
        try FakeServer.answer("POST /airline/create", with: Airline.Session(airline: old, token: "ffb_fresh"))
        try FakeServer.answer("POST /airline/old1/link", with: old)

        try await signIn.linkCurrentAirline(with: proof("001234.test.1234"))

        XCTAssertEqual(requests("/link").first?.request.value(forHTTPHeaderField: "Authorization"), "Bearer ffb_fresh")
        XCTAssertEqual(store.token, "ffb_fresh")
    }

    func testDisconnectWithApple() async throws {
        let mine = airline("old1", apple: "001234.test.1234")
        store.currentAirline = mine
        store.token = "ffb_old"
        try FakeServer.answer("POST /airline/unlink", with: Airline.Session(airline: mine, token: "ffb_after"))

        try await signIn.unlinkCurrentAirline(with: proof("001234.test.1234"))

        let sent = requests("/airline/unlink")
        XCTAssertEqual(json(sent.first?.body)?["identity_token"] as? String, "apple-identity")
        XCTAssertEqual(json(sent.first?.body)?["nonce"] as? String, "raw-nonce-0123456789")
        XCTAssertNil(sent.first?.request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(store.token, "ffb_after", "the server ended the old one")
    }

    /// It would start the session of another airline
    func testAnotherAppleIDChangesNothing() async throws {
        store.currentAirline = airline("old1", apple: "001234.test.1234")
        store.token = "ffb_old"
        for action in [signIn.linkCurrentAirline(with:), signIn.unlinkCurrentAirline(with:)] {
            do {
                try await action(proof("009999.other.9999"))
                XCTFail("did not throw")
            } catch {
                XCTAssertEqual(error as? FlyFunSignInError, .otherAppleID)
            }
        }
        XCTAssertTrue(FakeServer.requests.isEmpty)
        XCTAssertEqual(store.token, "ffb_old")
    }

    func testOldTokenIsKeptWhenTheLinkIsRefused() async throws {
        store.currentAirline = airline("old1", apple: "001234.test.1234")
        store.token = "ffb_old"
        try answerFlyFun("new1", token: "ffb_new")
        FakeServer.answer("POST /airline/old1/link", 409, json: Data("{\"detail\": \"linked elsewhere\"}".utf8))

        let outcome = try await signInAndConnect()

        guard case .oldAirlineLinkedElsewhere(let found) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(found.airline.airlineIdentifier, "new1")
        XCTAssertEqual(store.token, "ffb_old", "never deleted before a link worked")
        XCTAssertEqual(store.currentAirline?.airlineIdentifier, "old1")

        signIn.startFresh(with: found)
        XCTAssertEqual(store.token, "ffb_new")
        XCTAssertEqual(store.currentAirline?.airlineIdentifier, "new1")
    }

    func testARefusedOldTokenNeedsApple() async throws {
        store.currentAirline = airline("old1", apple: "001234.test.1234")
        store.token = "ffb_old"
        try answerFlyFun("new1")
        FakeServer.answer("POST /airline/old1/link", 401, json: Data("{\"detail\": \"invalid token\"}".utf8))
        FakeServer.answer("GET /airline/old1", 401, json: Data("{\"detail\": \"invalid token\"}".utf8))

        let outcome = try await signInAndConnect()

        guard case .oldAirlineNeedsApple = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(requests("/airline/old1").first?.request.value(forHTTPHeaderField: "Authorization"), "Bearer ffb_old",
                       "the token is checked with the airline before it is forgotten")
        XCTAssertNil(store.token, "the airline refused it: forgotten")
        XCTAssertNotEqual(store.currentAirline?.airlineIdentifier, "new1", "the new airline isn't started without asking")
    }

    /// The server answers 401 to a bad ticket too: that must not cost the device its token
    func testARefusedTicketOnLinkKeepsTheOldToken() async throws {
        store.currentAirline = airline("old1", apple: "001234.test.1234")
        store.token = "ffb_old"
        try answerFlyFun("new1")
        FakeServer.answer("POST /airline/old1/link", 401, json: Data("{\"detail\": \"invalid ticket\"}".utf8))
        try FakeServer.answer("GET /airline/old1", with: airline("old1", apple: "001234.test.1234"))

        do {
            _ = try await signInAndConnect()
            XCTFail("did not throw")
        } catch {
            XCTAssertEqual(error as? FlyFunSignInError, .ticketRefused)
        }
        XCTAssertEqual(store.token, "ffb_old")
        XCTAssertFalse(store.expired)
        XCTAssertEqual(store.currentAirline?.airlineIdentifier, "old1")
    }

    func testLinkToAnAirlineThatIsGoneNeedsApple() async throws {
        store.currentAirline = airline("old1", apple: "001234.test.1234")
        store.token = "ffb_old"
        try answerFlyFun("new1")
        // FakeServer answers 404 to link and to the airline itself
        let outcome = try await signInAndConnect()
        guard case .oldAirlineNeedsApple = outcome else { return XCTFail("\(outcome)") }
    }

    func testLinkWithSignInOffKeepsTheSession() async throws {
        // 404 on link, but the airline is there: FLYFUN_SIGNIN is off
        try FakeServer.answer("GET /airline/air1", with: store.currentAirline!)
        do {
            try await signIn.linkCurrentAirline()
            XCTFail("did not throw")
        } catch {
            XCTAssertEqual(error as? FlyFunSignInError, .notAvailable)
        }
        XCTAssertEqual(store.token, "ffb_test")
        XCTAssertFalse(store.expired)
    }

    func testSignInErrorsAreReadable() {
        XCTAssertEqual(FlyFunSignInError.forUser(URLError(.userAuthenticationRequired)) as? FlyFunSignInError, .signInRefused)
        XCTAssertEqual(FlyFunSignInError.forUser(URLError(.notConnectedToInternet)) as? FlyFunSignInError, .unreachable)
        XCTAssertEqual(FlyFunSignInError.forUser(FlyFunSignInError.linkedElsewhere) as? FlyFunSignInError, .linkedElsewhere)
    }

    func testConnectWithARefusedTicketKeepsTheSession() async throws {
        FakeServer.answer("POST /airline/air1/link", 401, json: Data("{\"detail\": \"invalid ticket\"}".utf8))
        try FakeServer.answer("GET /airline/air1", with: store.currentAirline!)
        do {
            try await signIn.linkCurrentAirline()
            XCTFail("did not throw")
        } catch {
            XCTAssertEqual(error as? FlyFunSignInError, .ticketRefused)
        }
        XCTAssertEqual(store.token, "ffb_test")
        XCTAssertFalse(store.expired)
    }

    // MARK: - Updating from 3.0: no token

    func testWithoutATokenTheOldAirlineNeedsApple() async throws {
        store.currentAirline = nil
        store.token = nil
        try answerFlyFun("new1")

        let outcome = try await signIn.signIn(device: DeviceAirline(airlineIdentifier: "old1", token: nil))

        guard case .oldAirlineNeedsApple(let found) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(found.airline.airlineIdentifier, "new1")
        XCTAssertNil(store.token, "nothing started until the user chooses")
        XCTAssertTrue(requests("/link").isEmpty)
    }

    func testAfterSignInWithAppleTheAirlineIsLinked() async throws {
        // Sign in with Apple (airline/create) started the old airline's session
        store.currentAirline = airline("old1", apple: "001234.test.1234")
        store.token = "ffb_apple"
        try FakeServer.answer("POST /airline/old1/link", with: airline("old1", apple: "001234.test.1234"))

        let linked = try await signIn.linkCurrentAirline()

        XCTAssertEqual(linked.airlineIdentifier, "old1")
        XCTAssertEqual(requests("/airline/old1/link").first?.request.value(forHTTPHeaderField: "Authorization"), "Bearer ffb_apple")
        XCTAssertEqual(store.token, "ffb_apple")
    }

    // MARK: - Not on yet, and FlyFun refusing

    func testBoardingServerWithoutFlyFunSignIn() async {
        FakeServer.answer("POST /airline/flyfun", 404, json: Data("{\"detail\": \"Not Found\"}".utf8))
        do {
            _ = try await signIn.signIn(device: DeviceAirline(airlineIdentifier: nil, token: nil))
            XCTFail("did not throw")
        } catch {
            XCTAssertEqual(error as? FlyFunSignInError, .notAvailable)
        }
    }

    func testWeatherWithoutTicketsForBoarding() async {
        FakeServer.answer("POST /auth/app-ticket", 404, json: Data("{\"detail\": \"Not Found\"}".utf8))
        do {
            _ = try await signIn.signIn(device: DeviceAirline(airlineIdentifier: nil, token: nil))
            XCTFail("did not throw")
        } catch {
            XCTAssertEqual(error as? FlyFunSignInError, .notAvailable)
        }
        XCTAssertTrue(requests("/airline/flyfun").isEmpty)
    }

    func testWeatherFailingIsReadable() async {
        for status in [500, 429] {
            FakeServer.answer("POST /auth/app-ticket", status, json: Data("{\"detail\": \"oops\"}".utf8))
            do {
                _ = try await flyfun.boardingTicket()
                XCTFail("did not throw")
            } catch {
                XCTAssertEqual(error as? FlyFunSignInError, .unreachable, "\(status)")
            }
        }
        XCTAssertTrue(flyfun.isSignedIn)
    }

    func testA401FromWeatherSignsOutOfFlyFunOnly() async {
        FakeServer.answer("POST /auth/app-ticket", 401, json: Data("{\"detail\": \"expired\"}".utf8))
        do {
            _ = try await signIn.signIn(device: DeviceAirline(airlineIdentifier: "air1", token: "ffb_test"))
            XCTFail("did not throw")
        } catch {
            XCTAssertEqual(error as? FlyFunSignInError, .notSignedInToFlyFun)
        }
        XCTAssertFalse(flyfun.isSignedIn, "the FlyFun token is cleared")
        XCTAssertEqual(store.token, "ffb_test", "the airline's session goes on")
        XCTAssertFalse(store.expired)
    }

    /// The FlyFun cookie's domain covers the boarding server: its session keeps no cookies
    func testTheBoardingSessionHasNoCookies() {
        let configuration = RemoteService.ownSession().configuration
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertEqual(configuration.httpCookieAcceptPolicy, .never)
    }

    func testNoTicketWithoutAFlyFunAccount() async {
        flyfun.signOut()
        do {
            _ = try await signIn.signIn(device: DeviceAirline(airlineIdentifier: nil, token: nil))
            XCTFail("did not throw")
        } catch {
            XCTAssertEqual(error as? FlyFunSignInError, .notSignedInToFlyFun)
        }
        XCTAssertTrue(FakeServer.requests.isEmpty)
    }
}
