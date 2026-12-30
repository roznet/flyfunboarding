//
//  flyfunboardingTests.swift
//  flyfunboardingTests
//
//  Created by Brice Rosenzweig on 10/03/2023.
//

import XCTest
import RZUtilsSwift
@testable import flyfunboarding

final class flyfunboardingTests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testSamples() throws {
        let tickets = Samples.tickets
        XCTAssertGreaterThan(tickets.count, 0)
        let aircrafts = Samples.aircrafts
        XCTAssertGreaterThan(aircrafts.count, 0)
        let passengers = Samples.passengers
        XCTAssertGreaterThan(passengers.count, 0)
        let flights = Samples.flights
        XCTAssertGreaterThan(flights.count, 0)
        
    }

    

}

/// Calls every endpoint the app uses, through RemoteService, on a real server: checks that
/// the two still agree on routes and JSON. Needs a local server at `flyfun_base_url_simulator`
/// and is skipped otherwise. See designs/ios-server-contract.md.
final class serverContractTests: XCTestCase {
    typealias AppSettings = flyfunboarding.Settings
    
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FFB_CONTRACT"] != nil, "Set FFB_CONTRACT to test against the local server")
    }
    
    /// The value the call returned, nil if it threw
    private func result<T>(_ name: String, line: UInt = #line, _ call: () async throws -> T) async -> T? {
        do {
            return try await call()
        }catch{
            XCTFail("\(name) failed: \(error)", line: line)
            return nil
        }
    }
    private func succeeds(_ name: String, line: UInt = #line, _ call: () async throws -> Void) async {
        _ = await result(name, line: line, call)
    }
    
    /// Airline without Sign in with Apple, which can't be automated: its id is its token
    private func signInForTest() async {
        let identifier = "contract.\(UUID().uuidString.lowercased())"
        let airline : Airline? = await result("airline/create") {
            var request = URLRequest(url: URL(string: "airline/create", relativeTo: Secrets.shared.flyfunApiUrl)!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["apple_identifier": identifier, "airline_name": "Contract"])
            let (data, _) = try await URLSession.shared.data(for: request)
            return try RemoteService.decoder.decode(Airline.self, from: data)
        }
        if let airline = airline {
            AppSettings.shared.signedIn(session: Airline.Session(airline: airline, token: identifier))
        }
    }
    
    func testEveryCall() async throws {
        XCTAssertEqual(Secrets.shared.flyfunApiUrl.host?.hasPrefix("localhost"), true)
        try XCTSkipUnless(AppSettings.shared.accessToken == nil, "Signed in on this simulator, not replacing it")
        continueAfterFailure = true
        let remote = RemoteService.shared
        await signInForTest()
        guard AppSettings.shared.currentAirline != nil else { XCTFail("no airline"); return }
        await everyCall(remote)
        await flyFunCallsRefuseABadTicket(remote)
        await succeeds("delete airline") { try await remote.deleteCurrentAirline() }
        AppSettings.shared.currentAirline = nil
    }
    
    /// The two FlyFun calls (#24) can't succeed without weather: a made-up ticket checks that the
    /// server understands them and refuses. 404 while FLYFUN_SIGNIN is off, 401 when it is on
    /// (503 if it can't reach FlyFun).
    private func flyFunCallsRefuseABadTicket(_ remote: RemoteService) async {
        let ticket = "not-a-real-ticket"
        do {
            _ = try await remote.flyfunSession(ticket: ticket, airlineName: nil)
            XCTFail("airline/flyfun accepted a made-up ticket")
        }catch{
            XCTAssertTrue(error as? FlyFunSignInError == .notAvailable
                          || [.server(status: 401), .server(status: 503)].contains(error as? RemoteError), "airline/flyfun: \(error)")
        }
        guard let airline = AppSettings.shared.airlineIdentifier, let token = AppSettings.shared.accessToken else { return }
        do {
            _ = try await remote.link(airlineIdentifier: airline, token: token, ticket: ticket)
            XCTFail("link accepted a made-up ticket")
        }catch{
            XCTAssertTrue([.notAvailable, .ticketRefused].contains(error as? FlyFunSignInError)
                          || error as? RemoteError == .server(status: 503), "link: \(error)")
        }
        XCTAssertNotNil(AppSettings.shared.accessToken, "a refused ticket ended the session")
    }
    
    /// Everything but signing in and deleting the airline
    private func everyCall(_ remote: RemoteService) async {
        
        // Airline
        let got1 = await result("get airline") { try await remote.retrieveCurrentAirline() }
        XCTAssertEqual(got1?.airlineName, "Contract")
        let got2 = await result("rename") { try await remote.renameCurrentAirline(name: "Renamed") }
        XCTAssertEqual(got2?.airlineName, "Renamed")
        await succeeds("keys") { try await remote.retrieveAndCheckCurrentAirlineKeys() }
        XCTAssertTrue(AppSettings.shared.airlinePublicKey.contains("PUBLIC KEY"), "keys not understood")
        var settings = await result("get settings") { try await remote.retrieveAirlineSettings() } ?? Airline.Settings()
        settings.customLabel = "Zone"
        settings.background = "rgb(1,2,3)"
        let updated = await result("update settings") { try await remote.updateAirlineSettings(settings: settings) }
        XCTAssertEqual(updated?.customLabel, "Zone")
        XCTAssertEqual(updated?.background, "rgb(1,2,3)")
        
        // Aircraft
        let created = await result("create aircraft") { try await remote.registerAircraft(aircraft: Aircraft(registration: "N1", type: "SR22")) }
        guard let aircraft = await result("edit aircraft", { try await remote.registerAircraft(aircraft: created!.with(newRegistration: "N2", newType: "SR22T")) }) else { return }
        XCTAssertEqual(aircraft.aircraft_identifier, created?.aircraft_identifier)
        let aircrafts = await result("aircraft list") { try await remote.retrieveAircraftList() }
        XCTAssertEqual(aircrafts?.map { $0.registration }, ["N2"])
        XCTAssertEqual(aircrafts?.first?.stats?.first?.count, 0)
        
        // Passenger
        guard let added = await result("create passenger", { try await remote.registerPassenger(passenger: Passenger(name: "P")) }),
              let passenger = await result("edit passenger", { try await remote.registerPassenger(passenger: added.with(newFormattedName: "Q")) })
        else { return }
        XCTAssertEqual(passenger.passenger_identifier, added.passenger_identifier)
        
        // Flight
        let plan = Flight(destination: Flight.ICAO(icao: "LFAT"), origin: Flight.ICAO(icao: "EGTF"), gate: "1", flightNumber: "FF1", aircraft: aircraft, scheduledDepartureDate: Date(timeIntervalSince1970: 1_800_000_000))
        // the time zones are filled in before sending, as FlightEditView does
        var zoned = plan
        zoned.origin.timezone = TimeZone(identifier: "Europe/London")
        zoned.destination.timezone = TimeZone(identifier: "Europe/Paris")
        guard let scheduled = await result("schedule flight", { try await remote.scheduleFlight(flight: zoned) }) else { return }
        XCTAssertEqual(scheduled.scheduledDepartureDate, plan.scheduledDepartureDate)
        XCTAssertEqual(scheduled.origin.timezoneIdentifier, "Europe/London")
        XCTAssertEqual(scheduled.destination.timezoneIdentifier, "Europe/Paris")
        XCTAssertEqual(scheduled.aircraft.aircraft_identifier, aircraft.aircraft_identifier)
        let got3 = await result("flight list") { try await remote.retrieveFlightList() }
        XCTAssertEqual(got3?.first?.stats?.first?.count, 0)
        
        // Ticket
        let new = Ticket(passenger: passenger, flight: scheduled, seatNumber: "1A", customLabelValue: "2")
        guard let issued = await result("issue ticket", { try await remote.issueTicket(ticket: new) }) else { return }
        check(issued, "issued", scheduled, passenger)
        // the app edits a ticket by issuing it again, from what the server returned
        let changed = await result("edit issued ticket") { try await remote.issueTicket(ticket: issued.with(seatNumber: "2B", customLabelValue: "")) }
        XCTAssertEqual(changed?.ticket_identifier, issued.ticket_identifier)
        XCTAssertEqual(changed?.seatNumber, "2B")
        XCTAssertEqual(changed?.customLabelValue, "", "cleared label")
        
        for (name, tickets) in [
            ("ticket list", await result("ticket list") { try await remote.retrieveTicketList() }),
            ("tickets of flight", await result("tickets of flight") { try await remote.retrieveTicketList(flight: scheduled) }),
            ("tickets of passenger", await result("tickets of passenger") { try await remote.retrieveTicketList(passenger: passenger) })
        ] {
            XCTAssertEqual(tickets?.count, 1, name)
            if let ticket = tickets?.first {
                check(ticket, name, scheduled, passenger)
            }
        }
        if let ticket = await result("ticket list", { try await remote.retrieveTicketList() })?.first {
            let got4 = await result("edit listed ticket") { try await remote.issueTicket(ticket: ticket.with(seatNumber: "3C", customLabelValue: "4")) }
            XCTAssertEqual(got4?.seatNumber, "3C")
        }
        
        // Amend, then see it in the lists
        let amended = await result("amend flight") { try await remote.amendFlight(flight: scheduled.with(gate: "9")) }
        XCTAssertEqual(amended?.gate, "9")
        XCTAssertEqual(amended?.flight_identifier, scheduled.flight_identifier)
        let got5 = await result("flights of aircraft") { try await remote.retrieveFlightList(aircraft: aircraft) }
        XCTAssertEqual(got5?.map { $0.gate }, ["9"])
        let got6 = await result("ticket list") { try await remote.retrieveTicketList() }
        XCTAssertEqual(got6?.first?.flight.gate, "9")
        let got7 = await result("passenger list") { try await remote.retrievePassengerList() }
        XCTAssertEqual(got7?.first?.stats?.first?.count, 1)
        
        // Boarding pass page, and the ticket scanned from its QR code
        if let url = issued.disclaimerUrl {
            let page = await result("boarding pass page") { () async throws -> String? in
                let (data, response) = try await URLSession.shared.data(from: url)
                return (response as? HTTPURLResponse)?.statusCode == 200 ? String(data: data, encoding: .utf8) : nil
            } ?? nil
            if let line = page?.components(separatedBy: "id=\"signature-data\">").dropFirst().first?.components(separatedBy: "</script>").first,
               let signature = try? JSONDecoder().decode(Ticket.Signature.self, from: Data(line.utf8)) {
                let got8 = await result("verify ticket") { try await remote.verifyTicket(signature: signature) }
                XCTAssertEqual(got8?.ticket_identifier, issued.ticket_identifier)
            }else{
                XCTFail("no QR code the app can read")
            }
        }
        
        // Delete
        await succeeds("delete ticket") { try await remote.deleteTicket(ticket: issued) }
        await succeeds("delete flight") { try await remote.deleteFlight(flight: scheduled) }
        await succeeds("delete aircraft") { try await remote.deleteAircraft(aircraft: aircraft) }
        let got9 = await result("aircraft list") { try await remote.retrieveAircraftList() }
        XCTAssertEqual(got9?.count, 0)
    }
    
    /// The app needs the identifiers inside the ticket to edit it
    private func check(_ ticket: Ticket, _ name: String, _ flight: Flight, _ passenger: Passenger, line: UInt = #line) {
        XCTAssertNotNil(ticket.ticket_identifier, name, line: line)
        XCTAssertEqual(ticket.flight.flight_identifier, flight.flight_identifier, "\(name): flight identifier", line: line)
        XCTAssertEqual(ticket.flight.aircraft.aircraft_identifier, flight.aircraft.aircraft_identifier, "\(name): aircraft identifier", line: line)
        XCTAssertEqual(ticket.passenger.passenger_identifier, passenger.passenger_identifier, "\(name): passenger identifier", line: line)
        XCTAssertEqual(ticket.passenger.formattedName, passenger.formattedName, name, line: line)
    }
}
