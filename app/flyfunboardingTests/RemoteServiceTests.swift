//  MIT License
//
//  Created on 29/12/2026 for flyfunboardingTests
//
//  Copyright (c) 2026 Brice Rosenzweig
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

import XCTest
@testable import flyfunboarding

/// Answers the app's requests in place of the boarding server, and records them.
final class FakeServer : URLProtocol {
    enum Answer {
        case status(Int, Data)
        case failure(URLError.Code)
    }
    /// Keyed by "METHOD /path", the path without the base url's /api/v1
    static var answers : [String:Answer] = [:]
    static var requests : [(request: URLRequest, body: Data?)] = []
    /// Runs before a request is answered: what happens in the app meanwhile
    static var beforeAnswer : (() -> Void)? = nil

    static func reset() {
        answers = [:]
        requests = []
        beforeAnswer = nil
    }
    static func answer(_ key : String, _ status : Int = 200, json : Data) {
        answers[key] = .status(status, json)
    }
    static func answer<T : Encodable>(_ key : String, with object : T) throws {
        answers[key] = .status(200, try RemoteService.encoder.encode(object))
    }

    static let base = URL(string: "https://boarding.test/api/v1/")!

    /// A session that only reaches this fake server
    static var session : URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServer.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        // URLSession hands the body to a protocol as a stream
        var body : Data? = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            var data = Data()
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            stream.close()
            body = data
        }
        Self.requests.append((request, body))
        Self.beforeAnswer?()

        let url = request.url!
        let path = url.path.replacingOccurrences(of: Self.base.path, with: "")
        let key = "\(request.httpMethod ?? "GET") \(path)"
        switch Self.answers[key] ?? .status(404, Data("{\"detail\": \"Not Found\"}".utf8)) {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .status(let status, let data):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

/// The session kept in memory, not in the keychain
final class MemoryStore : RemoteSessionStore {
    var currentAirline : Airline? = Airline(airlineName: "Test Air", appleIdentifier: "001234.test.1234", airlineId: 1, airlineIdentifier: "air1")
    var token : String? = "ffb_test"
    var airlineIdentifier : String? { currentAirline?.airlineIdentifier }
    var authorizationBearer : String? { token.map { "Bearer \($0)" } }
    var airlinePublicKey : String = ""
    var expired = false

    func signedIn(session: Airline.Session) {
        token = session.token
        currentAirline = session.airline
    }
    func sessionExpired() {
        token = nil
        expired = true
    }
}

/// Each RemoteService call against `FakeServer`: the request it sends, what it makes of the
/// answer, and how it fails.
final class RemoteServiceTests : XCTestCase {
    var store = MemoryStore()
    var remote : RemoteService!

    override func setUp() {
        FakeServer.reset()
        store = MemoryStore()
        remote = RemoteService(baseUrl: FakeServer.base, store: store, session: FakeServer.session)
    }

    // MARK: - helpers

    var aircraft : Aircraft { Aircraft(registration: "N1TST", type: "SR22", aircraft_id: 3, aircraft_identifier: "ac1") }
    var passenger : Passenger {
        var rv = Passenger(name: "Test Passenger")
        rv.passenger_identifier = "pa1"
        return rv
    }
    var flight : Flight {
        var rv = Flight(destination: Flight.ICAO(icao: "LFAT"), origin: Flight.ICAO(icao: "EGTF"), gate: "1", flightNumber: "TS1",
                        aircraft: aircraft, scheduledDepartureDate: Date(timeIntervalSince1970: 1_800_000_000))
        rv.flight_identifier = "fl1"
        return rv
    }
    var ticket : Ticket {
        var rv = Ticket(passenger: passenger, flight: flight, seatNumber: "1A", customLabelValue: "")
        rv.ticket_identifier = "tk1"
        return rv
    }

    /// The one request the call sent
    private func sent(line : UInt = #line) -> (request: URLRequest, body: Data?)? {
        XCTAssertEqual(FakeServer.requests.count, 1, "requests sent", line: line)
        return FakeServer.requests.last
    }
    private func checkSent(_ method : String, _ path : String, authorized : Bool = true, line : UInt = #line) {
        guard let (request, _) = sent(line: line) else { return }
        XCTAssertEqual(request.httpMethod, method, line: line)
        XCTAssertEqual(request.url?.absoluteString, "https://boarding.test/api/v1/\(path)", line: line)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), authorized ? "Bearer ffb_test" : nil, line: line)
    }
    private func sentJSON(line : UInt = #line) -> [String:Any]? {
        guard let body = sent(line: line)?.body,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String:Any]
        else { XCTFail("no json body", line: line); return nil }
        return json
    }
    private func assertThrows<T>(_ expected : RemoteError, line : UInt = #line, _ call : () async throws -> T) async {
        do {
            _ = try await call()
            XCTFail("did not throw", line: line)
        }catch{
            XCTAssertEqual(error as? RemoteError, expected, line: line)
        }
    }

    // MARK: - Airline

    func testSignIn() async throws {
        store.currentAirline = nil
        store.token = nil
        FakeServer.answer("POST /airline/create", json: Data("""
        {"airline_id": 12, "airline_identifier": "air2", "apple_identifier": "001234.test.1234", "airline_name": "Test Air", "token": "ffb_new"}
        """.utf8))
        let airline = try await remote.signIn(identityToken: "a.b.c", nonce: BoardingAppleNonce(raw: "raw"), airlineName: "Test Air")
        XCTAssertEqual(airline.airlineIdentifier, "air2")
        checkSent("POST", "airline/create", authorized: false)
        XCTAssertEqual(sentJSON()?["identity_token"] as? String, "a.b.c")
        XCTAssertEqual(sentJSON()?["nonce"] as? String, "raw")
        XCTAssertEqual(store.token, "ffb_new", "session started")
        XCTAssertEqual(store.currentAirline?.airlineIdentifier, "air2")
    }

    func testSignInRefused() async {
        store.currentAirline = nil
        store.token = nil
        FakeServer.answer("POST /airline/create", 401, json: Data("{\"detail\": \"invalid token\"}".utf8))
        await assertThrows(.server(status: 401)) {
            try await remote.signIn(identityToken: "a.b.c", nonce: BoardingAppleNonce(raw: "raw"), airlineName: nil)
        }
        XCTAssertNil(store.token)
        XCTAssertFalse(store.expired, "not signed in: nothing expired")
    }

    func testRetrieveCurrentAirline() async throws {
        try FakeServer.answer("GET /airline/air1", with: store.currentAirline!)
        let airline = try await remote.retrieveCurrentAirline()
        XCTAssertEqual(airline.airlineName, "Test Air")
        checkSent("GET", "airline/air1")
    }

    func testRenameCurrentAirline() async throws {
        let renamed = Airline(airlineName: "Renamed Air", appleIdentifier: "001234.test.1234", airlineId: 1, airlineIdentifier: "air1")
        try FakeServer.answer("POST /airline/air1", with: renamed)
        let airline = try await remote.renameCurrentAirline(name: "Renamed Air")
        XCTAssertEqual(airline.airlineName, "Renamed Air")
        checkSent("POST", "airline/air1")
        XCTAssertEqual(sentJSON()?["airline_name"] as? String, "Renamed Air")
        XCTAssertEqual(store.currentAirline?.airlineName, "Renamed Air")
    }

    func testSignOut() async {
        FakeServer.answer("DELETE /airline/air1/token", json: Data("{}".utf8))
        await remote.signOut()
        checkSent("DELETE", "airline/air1/token")
        XCTAssertNil(store.currentAirline)
    }

    func testSignOutOffline() async {
        FakeServer.answers["DELETE /airline/air1/token"] = .failure(.notConnectedToInternet)
        await remote.signOut()
        XCTAssertNil(store.currentAirline, "signed out here whatever happens")
    }

    func testDeleteCurrentAirline() async throws {
        FakeServer.answer("DELETE /airline/air1", json: Data("{}".utf8))
        try await remote.deleteCurrentAirline()
        checkSent("DELETE", "airline/air1")
    }

    func testKeys() async throws {
        FakeServer.answer("GET /airline/air1/keys", json: Data("{\"baseName\": \"air1\", \"publicKey\": \"KEY1\"}".utf8))
        try await remote.retrieveAndCheckCurrentAirlineKeys()
        checkSent("GET", "airline/air1/keys")
        XCTAssertEqual(store.airlinePublicKey, "KEY1")
    }

    func testAirlineSettings() async throws {
        var settings = Airline.Settings()
        settings.customLabel = "Zone"
        try FakeServer.answer("GET /airline/air1/settings", with: settings)
        let got = try await remote.retrieveAirlineSettings()
        XCTAssertEqual(got.customLabel, "Zone")
        checkSent("GET", "airline/air1/settings")

        FakeServer.reset()
        try FakeServer.answer("POST /airline/air1/settings", with: settings)
        let updated = try await remote.updateAirlineSettings(settings: settings)
        XCTAssertEqual(updated.customLabel, "Zone")
        checkSent("POST", "airline/air1/settings")
    }

    // MARK: - Aircraft

    func testAircraftList() async throws {
        try FakeServer.answer("GET /airline/air1/aircraft/list", with: [aircraft])
        let list = try await remote.retrieveAircraftList()
        XCTAssertEqual(list.map { $0.aircraft_identifier }, ["ac1"])
        checkSent("GET", "airline/air1/aircraft/list")
    }

    func testRegisterAircraft() async throws {
        try FakeServer.answer("POST /airline/air1/aircraft/create", with: aircraft)
        let got = try await remote.registerAircraft(aircraft: Aircraft(registration: "N1TST", type: "SR22"))
        XCTAssertEqual(got.aircraft_identifier, "ac1")
        checkSent("POST", "airline/air1/aircraft/create")
        XCTAssertEqual(sentJSON()?["registration"] as? String, "N1TST")
    }

    func testDeleteAircraft() async throws {
        FakeServer.answer("DELETE /airline/air1/aircraft/ac1", json: Data("{}".utf8))
        try await remote.deleteAircraft(aircraft: aircraft)
        checkSent("DELETE", "airline/air1/aircraft/ac1")
    }

    func testDeleteAircraftWithoutIdentifier() async {
        await assertThrows(.invalidRequest) {
            try await remote.deleteAircraft(aircraft: Aircraft(registration: "N1TST", type: "SR22"))
        }
        XCTAssertTrue(FakeServer.requests.isEmpty, "nothing sent")
    }

    // MARK: - Passengers

    func testPassengerList() async throws {
        try FakeServer.answer("GET /airline/air1/passenger/list", with: [passenger])
        let list = try await remote.retrievePassengerList()
        XCTAssertEqual(list.map { $0.passenger_identifier }, ["pa1"])
        checkSent("GET", "airline/air1/passenger/list")
    }

    func testRegisterPassenger() async throws {
        try FakeServer.answer("POST /airline/air1/passenger/create", with: passenger)
        let got = try await remote.registerPassenger(passenger: Passenger(name: "Test Passenger"))
        XCTAssertEqual(got.passenger_identifier, "pa1")
        checkSent("POST", "airline/air1/passenger/create")
        XCTAssertEqual(sentJSON()?["formattedName"] as? String, "Test Passenger")
    }

    // MARK: - Flights

    func testFlightList() async throws {
        try FakeServer.answer("GET /airline/air1/flight/list", with: [flight])
        let list = try await remote.retrieveFlightList()
        XCTAssertEqual(list.map { $0.flight_identifier }, ["fl1"])
        checkSent("GET", "airline/air1/flight/list")
    }

    func testFlightsOfAircraft() async throws {
        try FakeServer.answer("GET /airline/air1/aircraft/ac1/flights", with: [flight])
        let list = try await remote.retrieveFlightList(aircraft: aircraft)
        XCTAssertEqual(list.count, 1)
        checkSent("GET", "airline/air1/aircraft/ac1/flights")
    }

    func testScheduleFlight() async throws {
        try FakeServer.answer("POST /airline/air1/flight/plan/ac1", with: flight)
        let got = try await remote.scheduleFlight(flight: flight.asNewFlight)
        XCTAssertEqual(got.flight_identifier, "fl1")
        XCTAssertEqual(got.scheduledDepartureDate, flight.scheduledDepartureDate)
        checkSent("POST", "airline/air1/flight/plan/ac1")
        XCTAssertEqual(sentJSON()?["gate"] as? String, "1")
    }

    func testAmendFlight() async throws {
        try FakeServer.answer("POST /airline/air1/flight/amend/fl1", with: flight)
        _ = try await remote.amendFlight(flight: flight)
        checkSent("POST", "airline/air1/flight/amend/fl1")
    }

    func testDeleteFlight() async throws {
        FakeServer.answer("DELETE /airline/air1/flight/fl1", json: Data("{}".utf8))
        try await remote.deleteFlight(flight: flight)
        checkSent("DELETE", "airline/air1/flight/fl1")
    }

    // MARK: - Tickets

    func testTicketLists() async throws {
        for (path, call) in [
            ("ticket/list", { try await self.remote.retrieveTicketList() }),
            ("flight/fl1/tickets", { try await self.remote.retrieveTicketList(flight: self.flight) }),
            ("passenger/pa1/tickets", { try await self.remote.retrieveTicketList(passenger: self.passenger) }),
        ] as [(String, () async throws -> [Ticket])] {
            FakeServer.reset()
            try FakeServer.answer("GET /airline/air1/\(path)", with: [ticket])
            let list = try await call()
            XCTAssertEqual(list.map { $0.ticket_identifier }, ["tk1"], path)
            checkSent("GET", "airline/air1/\(path)")
        }
    }

    func testIssueTicket() async throws {
        try FakeServer.answer("POST /airline/air1/ticket/issue/fl1/pa1", with: ticket)
        let got = try await remote.issueTicket(ticket: Ticket(passenger: passenger, flight: flight, seatNumber: "1A", customLabelValue: ""))
        XCTAssertEqual(got.ticket_identifier, "tk1")
        checkSent("POST", "airline/air1/ticket/issue/fl1/pa1")
        XCTAssertEqual(sentJSON()?["seatNumber"] as? String, "1A")
    }

    func testDeleteTicket() async throws {
        FakeServer.answer("DELETE /airline/air1/ticket/tk1", json: Data("{}".utf8))
        try await remote.deleteTicket(ticket: ticket)
        checkSent("DELETE", "airline/air1/ticket/tk1")
    }

    func testVerifyTicket() async throws {
        let file = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "sample_validate_new", withExtension: "json"))
        let signature = try JSONDecoder().decode(Ticket.Signature.self, from: try Data(contentsOf: file))
        try FakeServer.answer("POST /airline/air1/ticket/verify", with: ticket)
        let got = try await remote.verifyTicket(signature: signature)
        XCTAssertEqual(got.ticket_identifier, "tk1")
        checkSent("POST", "airline/air1/ticket/verify")
        XCTAssertEqual(sentJSON()?["ticket"] as? String, signature.ticket)
    }

    // MARK: - Failures

    func testNotSignedIn() async {
        store.currentAirline = nil
        await assertThrows(.notSignedIn) { try await remote.retrieveAircraftList() }
        XCTAssertTrue(FakeServer.requests.isEmpty, "nothing sent")
    }

    func testUnreachable() async {
        FakeServer.answers["GET /airline/air1/aircraft/list"] = .failure(.notConnectedToInternet)
        await assertThrows(.unreachable) { try await remote.retrieveAircraftList() }
        XCTAssertFalse(store.expired)
        XCTAssertNotNil(store.token, "offline is not signed out")
    }

    func testServerError() async {
        FakeServer.answer("GET /airline/air1/aircraft/list", 500, json: Data("{\"detail\": \"oops\"}".utf8))
        await assertThrows(.server(status: 500)) { try await remote.retrieveAircraftList() }
        XCTAssertFalse(store.expired)
    }

    func testSessionExpired() async {
        FakeServer.answer("GET /airline/air1/aircraft/list", 401, json: Data("{\"detail\": \"expired\"}".utf8))
        await assertThrows(.sessionExpired) { try await remote.retrieveAircraftList() }
        XCTAssertTrue(store.expired)
        XCTAssertNil(store.token)
    }

    /// Several requests sent together: the first 401 ends the session, the next ones say the same
    func testSessionExpiredByAnotherRequest() async {
        FakeServer.answer("GET /airline/air1/aircraft/list", 401, json: Data("{\"detail\": \"expired\"}".utf8))
        FakeServer.beforeAnswer = { [store] in store.sessionExpired() }
        await assertThrows(.sessionExpired) { try await remote.retrieveAircraftList() }
        // but not once signed in again meanwhile
        store.token = "ffb_test"
        FakeServer.beforeAnswer = { [store] in store.token = "ffb_new" }
        await assertThrows(.server(status: 401)) { try await remote.retrieveAircraftList() }
        XCTAssertEqual(store.token, "ffb_new")
    }

    func testUnexpectedResponse() async {
        FakeServer.answer("GET /airline/air1/aircraft/list", json: Data("{\"not\": \"a list\"}".utf8))
        await assertThrows(.unexpectedResponse) { try await remote.retrieveAircraftList() }
    }

    func testErrorsHaveMessages() {
        for error in [RemoteError.notSignedIn, .invalidRequest, .unreachable, .sessionExpired, .server(status: 500), .unexpectedResponse] {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertTrue(RemoteError.server(status: 503).localizedDescription.contains("503"))
    }

    /// The boarding server must never get FlyFun's session: RemoteService doesn't use the
    /// shared session, which another part of the app could configure
    func testOwnSession() {
        XCTAssertFalse(RemoteService.shared.session === URLSession.shared)
    }
}
