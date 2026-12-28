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
    
    /// The value given to the completion, nil if the call failed
    private func result<T>(_ name: String, line: UInt = #line, _ call: (@escaping (T?) -> Void) -> Void) -> T? {
        let done = expectation(description: name)
        var rv : T? = nil
        call { rv = $0; done.fulfill() }
        wait(for: [done], timeout: 10)
        XCTAssertNotNil(rv, "\(name) failed", line: line)
        return rv
    }
    private func succeeds(_ name: String, line: UInt = #line, _ call: (@escaping (Bool) -> Void) -> Void) {
        let ok : Bool? = result(name, line: line) { done in call { done($0) } }
        XCTAssertEqual(ok, true, "\(name) refused", line: line)
    }
    
    /// Airline without Sign in with Apple, which can't be automated: its id is its token
    private func signInForTest() {
        let identifier = "contract.\(UUID().uuidString.lowercased())"
        let airline : Airline? = result("airline/create") { done in
            var request = URLRequest(url: URL(string: "airline/create", relativeTo: Secrets.shared.flyfunApiUrl)!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(["apple_identifier": identifier, "airline_name": "Contract"])
            URLSession.shared.dataTask(with: request) { data, _, _ in
                done(data.flatMap { try? RemoteService.decoder.decode(Airline.self, from: $0) })
            }.resume()
        }
        if let airline = airline {
            AppSettings.shared.signedIn(session: Airline.Session(airline: airline, token: identifier))
        }
    }
    
    func testEveryCall() throws {
        XCTAssertEqual(Secrets.shared.flyfunApiUrl.host?.hasPrefix("localhost"), true)
        try XCTSkipUnless(AppSettings.shared.accessToken == nil, "Signed in on this simulator, not replacing it")
        continueAfterFailure = true
        let remote = RemoteService.shared
        signInForTest()
        guard AppSettings.shared.currentAirline != nil else { XCTFail("no airline"); return }
        defer {
            succeeds("delete airline") { remote.deleteCurrentAirline(completion: $0) }
            AppSettings.shared.currentAirline = nil
        }
        
        // Airline
        XCTAssertEqual(result("get airline") { remote.retrieveCurrentAirline(completion: $0) }?.airlineName, "Contract")
        XCTAssertEqual(result("rename") { remote.renameCurrentAirline(name: "Renamed", completion: $0) }?.airlineName, "Renamed")
        remote.retrieveAndCheckCurrentAirlineKeys()
        let key = expectation(for: NSPredicate { _, _ in AppSettings.shared.airlinePublicKey.contains("PUBLIC KEY") }, evaluatedWith: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [key], timeout: 5), .completed, "keys not understood")
        var settings = result("get settings") { remote.retrieveAirlineSettings(completion: $0) } ?? Airline.Settings()
        settings.customLabel = "Zone"
        settings.background = "rgb(1,2,3)"
        let updated = result("update settings") { remote.updateAirlineSettings(settings: settings, completion: $0) }
        XCTAssertEqual(updated?.customLabel, "Zone")
        XCTAssertEqual(updated?.background, "rgb(1,2,3)")
        
        // Aircraft
        let created = result("create aircraft") { remote.registerAircraft(aircraft: Aircraft(registration: "N1", type: "SR22"), completion: $0) }
        guard let aircraft = result("edit aircraft", { remote.registerAircraft(aircraft: created!.with(newRegistration: "N2", newType: "SR22T"), completion: $0) }) else { return }
        XCTAssertEqual(aircraft.aircraft_identifier, created?.aircraft_identifier)
        let aircrafts = result("aircraft list") { remote.retrieveAircraftList(completion: $0) }
        XCTAssertEqual(aircrafts?.map { $0.registration }, ["N2"])
        XCTAssertEqual(aircrafts?.first?.stats?.first?.count, 0)
        
        // Passenger
        guard let added = result("create passenger", { remote.registerPassenger(passenger: Passenger(name: "P"), completion: $0) }),
              let passenger = result("edit passenger", { remote.registerPassenger(passenger: added.with(newFormattedName: "Q"), completion: $0) })
        else { return }
        XCTAssertEqual(passenger.passenger_identifier, added.passenger_identifier)
        
        // Flight
        let plan = Flight(destination: Flight.ICAO(icao: "LFAT"), origin: Flight.ICAO(icao: "EGTF"), gate: "1", flightNumber: "FF1", aircraft: aircraft, scheduledDepartureDate: Date(timeIntervalSince1970: 1_800_000_000))
        guard let scheduled = result("schedule flight", { remote.scheduleFlight(flight: plan, completion: $0) }) else { return }
        XCTAssertEqual(scheduled.scheduledDepartureDate, plan.scheduledDepartureDate)
        XCTAssertEqual(scheduled.origin.timezoneIdentifier, plan.origin.timezoneIdentifier)
        XCTAssertEqual(scheduled.aircraft.aircraft_identifier, aircraft.aircraft_identifier)
        XCTAssertEqual(result("flight list") { remote.retrieveFlightList(completion: $0) }?.first?.stats?.first?.count, 0)
        
        // Ticket
        let new = Ticket(passenger: passenger, flight: scheduled, seatNumber: "1A", customLabelValue: "2")
        guard let issued = result("issue ticket", { remote.issueTicket(ticket: new, completion: $0) }) else { return }
        check(issued, "issued", scheduled, passenger)
        // the app edits a ticket by issuing it again, from what the server returned
        let changed = result("edit issued ticket") { remote.issueTicket(ticket: issued.with(seatNumber: "2B", customLabelValue: ""), completion: $0) }
        XCTAssertEqual(changed?.ticket_identifier, issued.ticket_identifier)
        XCTAssertEqual(changed?.seatNumber, "2B")
        XCTAssertEqual(changed?.customLabelValue, "", "cleared label")
        
        for (name, tickets) in [
            ("ticket list", result("ticket list") { remote.retrieveTicketList(completion: $0) }),
            ("tickets of flight", result("tickets of flight") { remote.retrieveTicketList(flight: scheduled, completion: $0) }),
            ("tickets of passenger", result("tickets of passenger") { remote.retrieveTicketList(passenger: passenger, completion: $0) })
        ] {
            XCTAssertEqual(tickets?.count, 1, name)
            if let ticket = tickets?.first {
                check(ticket, name, scheduled, passenger)
            }
        }
        if let ticket = result("ticket list", { remote.retrieveTicketList(completion: $0) })?.first {
            XCTAssertEqual(result("edit listed ticket") { remote.issueTicket(ticket: ticket.with(seatNumber: "3C", customLabelValue: "4"), completion: $0) }?.seatNumber, "3C")
        }
        
        // Amend, then see it in the lists
        let amended = result("amend flight") { remote.amendFlight(flight: scheduled.with(gate: "9"), completion: $0) }
        XCTAssertEqual(amended?.gate, "9")
        XCTAssertEqual(amended?.flight_identifier, scheduled.flight_identifier)
        XCTAssertEqual(result("flights of aircraft") { remote.retrieveFlightList(aircraft: aircraft, completion: $0) }?.map { $0.gate }, ["9"])
        XCTAssertEqual(result("ticket list") { remote.retrieveTicketList(completion: $0) }?.first?.flight.gate, "9")
        XCTAssertEqual(result("passenger list") { remote.retrievePassengerList(completion: $0) }?.first?.stats?.first?.count, 1)
        
        // Boarding pass page, and the ticket scanned from its QR code
        if let url = issued.disclaimerUrl {
            let page = result("boarding pass page") { done in
                URLSession.shared.dataTask(with: url) { data, response, _ in
                    done((response as? HTTPURLResponse)?.statusCode == 200 ? data.flatMap { String(data: $0, encoding: .utf8) } : nil)
                }.resume()
            }
            if let line = page?.components(separatedBy: "var qrData = ").dropFirst().first?.components(separatedBy: ";\n").first,
               let signature = try? JSONDecoder().decode(Ticket.Signature.self, from: Data(line.utf8)) {
                XCTAssertEqual(result("verify ticket") { remote.verifyTicket(signature: signature, completion: $0) }?.ticket_identifier, issued.ticket_identifier)
            }else{
                XCTFail("no QR code the app can read")
            }
        }
        
        // Delete
        succeeds("delete ticket") { remote.deleteTicket(ticket: issued, completion: $0) }
        succeeds("delete flight") { remote.deleteFlight(flight: scheduled, completion: $0) }
        succeeds("delete aircraft") { remote.deleteAircraft(aircraft: aircraft, completion: $0) }
        XCTAssertEqual(result("aircraft list") { remote.retrieveAircraftList(completion: $0) }?.count, 0)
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
