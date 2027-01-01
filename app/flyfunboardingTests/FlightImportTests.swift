//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import XCTest
@testable import flyfunboarding
import RZFlight

/// Issue #24: the aircraft match, re-dating a previous flight and the flight drafts.
/// Names and numbers below are invented.

final class AircraftMatchTests: XCTestCase {
    func testRegistrationIgnoresCaseSpacesAndDashes() {
        let fleet = [Aircraft(registration: "N122DR", type: "SR22T"),
                     Aircraft(registration: "G-ABCD", type: "PA28")]
        for typed in ["g-abcd", "GABCD", "G ABCD", " g - a b c d "] {
            XCTAssertEqual(AircraftMatch.match(typed, in: fleet)?.type, "PA28", typed)
        }
        XCTAssertEqual(AircraftMatch.match("n122dr", in: fleet)?.type, "SR22T")
    }

    func testNoMatchMeansNewAircraft() {
        let fleet = [Aircraft(registration: "G-ABCD", type: "PA28")]
        XCTAssertNil(AircraftMatch.match("G-ABCE", in: fleet))
        XCTAssertNil(AircraftMatch.match("", in: fleet))
        XCTAssertNil(AircraftMatch.match(" - ", in: fleet))
        XCTAssertNil(AircraftMatch.match(nil, in: fleet))
        // An aircraft saved without a registration never matches an empty one
        XCTAssertNil(AircraftMatch.match("", in: [Aircraft(registration: "", type: "C172")]))
    }
}

final class FlightRedateTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!
    let paris = TimeZone(identifier: "Europe/Paris")!

    func date(_ iso: String) -> Date {
        return ISO8601DateFormatter().date(from: iso)!
    }

    func testTodayWhenStillAhead() {
        let next = FlightRedate.nextDeparture(after: date("2026-11-02T09:30:00Z"),
                                              now: date("2026-12-30T08:00:00Z"), zone: utc)
        XCTAssertEqual(next, date("2026-12-30T09:30:00Z"))
    }

    func testTomorrowWhenPast() {
        let next = FlightRedate.nextDeparture(after: date("2026-11-02T09:30:00Z"),
                                              now: date("2026-12-30T09:30:00Z"), zone: utc)
        XCTAssertEqual(next, date("2026-12-31T09:30:00Z"))
    }

    func testKeepsTheOriginsWallClockTimeAcrossDST() {
        // 09:00 in Paris in summer (07:00Z) is 09:00 in Paris in winter (08:00Z)
        let next = FlightRedate.nextDeparture(after: date("2026-07-10T07:00:00Z"),
                                              now: date("2026-12-30T06:00:00Z"), zone: paris)
        XCTAssertEqual(next, date("2026-12-30T08:00:00Z"))
    }

    func testUTCWithoutAZone() {
        let next = FlightRedate.nextDeparture(after: date("2026-07-10T07:00:00Z"),
                                              now: date("2026-12-30T06:00:00Z"))
        XCTAssertEqual(next, date("2026-12-30T07:00:00Z"))
    }

    func testTomorrowAcrossTheSpringChange() {
        // Paris: 29 March 2026, 02:00 -> 03:00. A 09:00 departure seen at 10:00 on the 28th is
        // 09:00 on the 29th, 07:00Z, not 08:00Z
        let next = FlightRedate.nextDeparture(after: date("2026-01-10T08:00:00Z"),
                                              now: date("2026-03-28T09:00:00Z"), zone: paris)
        XCTAssertEqual(next, date("2026-03-29T07:00:00Z"))
    }
}

final class FlightDraftTests: XCTestCase {
    func date(_ iso: String) -> Date {
        return ISO8601DateFormatter().date(from: iso)!
    }

    // invented plans, in the format RZFlight's parser reads
    static let planWithDate = """
    (FPL-GABCD-VG
    -PA28/L-S/C
    -EGTF0930
    -N0110VFR DCT
    -LFAT0050
    -DOF/270115)
    """
    static let planWithoutDate = """
    (FPL-GABCD-VG
    -PA28/L
    -EGTF0800
    -N0120VFR DCT
    -LFAT0025
    -0)
    """

    func testFromWeather() {
        let exchange = FlightExchange(route: Route(departure: "egtf", destination: " LFAT ",
                                                   aircraftType: "P28A",
                                                   departureTime: date("2027-01-15T09:30:00Z")),
                                      aircraft: .init(registration: "G-ABCD", type: nil))
        let draft = FlightDraft(exchange)
        XCTAssertEqual(draft.origin, "EGTF")
        XCTAssertEqual(draft.destination, "LFAT")
        XCTAssertEqual(draft.departure, date("2027-01-15T09:30:00Z"))
        XCTAssertEqual(draft.registration, "G-ABCD")
        // the route's type when the aircraft has none
        XCTAssertEqual(draft.aircraftType, "P28A")
        XCTAssertEqual(draft.provenance, .weather)
    }

    func testFromAFlightPlan() throws {
        let draft = try XCTUnwrap(FlightDraft(flightPlan: "copied: " + Self.planWithDate,
                                              keepingTimeOf: date("2026-12-30T12:00:00Z")))
        XCTAssertEqual(draft.origin, "EGTF")
        XCTAssertEqual(draft.destination, "LFAT")
        XCTAssertEqual(draft.departure, date("2027-01-15T09:30:00Z"))
        XCTAssertEqual(draft.registration, "GABCD")
        XCTAssertEqual(draft.aircraftType, "PA28")
        XCTAssertEqual(draft.provenance, .clipboard)
    }

    func testAPlanWithoutADateIsTheNextTimeInUTC() throws {
        // -EGTF0800 without DOF/: today implied, so the next 08:00Z
        let later = try XCTUnwrap(FlightDraft(flightPlan: Self.planWithoutDate,
                                              keepingTimeOf: date("2026-12-30T12:00:00Z"),
                                              now: date("2026-12-30T06:00:00Z")))
        XCTAssertEqual(later.origin, "EGTF")
        XCTAssertEqual(later.departure, date("2026-12-30T08:00:00Z"))
        let tomorrow = try XCTUnwrap(FlightDraft(flightPlan: Self.planWithoutDate,
                                                 keepingTimeOf: date("2026-12-30T12:00:00Z"),
                                                 now: date("2026-12-30T09:00:00Z")))
        XCTAssertEqual(tomorrow.departure, date("2026-12-31T08:00:00Z"))
    }

    func testRegistrationFromREGWhenFieldSevenIsACallsign() throws {
        let plan = Self.planWithDate.replacingOccurrences(of: "FPL-GABCD", with: "FPL-FFB123")
            .replacingOccurrences(of: "-DOF/270115)", with: "-DOF/270115 REG/GABCD)")
        let draft = try XCTUnwrap(FlightDraft(flightPlan: plan, keepingTimeOf: Date()))
        XCTAssertEqual(draft.registration, "GABCD")
    }

    func testNoPlanOnTheClipboard() {
        XCTAssertNil(FlightDraft(flightPlan: "EGTF to LFAT tomorrow", keepingTimeOf: Date()))
    }

    func testFromAPreviousFlight() {
        var flight = Flight.defaultFlight
        flight.origin = Flight.ICAO(icao: "EGTF")
        flight.origin.timezone = TimeZone(identifier: "Europe/London")
        flight.destination = Flight.ICAO(icao: "LFAT")
        flight.aircraft = Aircraft(registration: "G-ABCD", type: "PA28", aircraft_identifier: "abc")
        // 10:00 London in July = 09:00Z; seen at 08:00Z on 30 December: 10:00 London = 10:00Z today
        flight.scheduledDepartureDate = date("2026-07-10T09:00:00Z")
        let draft = FlightDraft(repeating: flight, now: date("2026-12-30T08:00:00Z"))
        XCTAssertEqual(draft.departure, date("2026-12-30T10:00:00Z"))
        XCTAssertEqual(draft.origin, "EGTF")
        XCTAssertEqual(draft.destination, "LFAT")
        XCTAssertEqual(draft.registration, "G-ABCD")
        XCTAssertEqual(draft.provenance, .previousFlight)
    }

    func testAircraftKnownNewOrNone() {
        let fleet = [Aircraft(registration: "G-ABCD", type: "PA28", aircraft_identifier: "known")]
        var draft = FlightDraft(origin: "EGTF", destination: "LFAT", departure: nil,
                                registration: "gabcd", aircraftType: "SR22", provenance: .weather)
        XCTAssertEqual(draft.aircraft(from: fleet)?.aircraft_identifier, "known")

        draft.registration = "g-wx yz"
        let new = draft.aircraft(from: fleet)
        XCTAssertEqual(new?.registration, "G-WXYZ")
        XCTAssertEqual(new?.type, "SR22")
        // created on the server only when the flight is saved
        XCTAssertNil(new?.aircraft_identifier)

        draft.registration = nil
        XCTAssertNil(draft.aircraft(from: fleet))
        draft.registration = " - "
        XCTAssertNil(draft.aircraft(from: fleet))
    }

    func testApplyIsTheOnlyWriterAndKeepsWhatTheDraftLacks() {
        let model = FlightViewModel(flight: Flight.defaultFlight, mode: .create)
        let before = model.scheduledDepartureDate
        model.gate = "B2"
        let draft = FlightDraft(origin: "EGTF", destination: "LFAT", departure: nil,
                                registration: "G-WXYZ", aircraftType: nil, provenance: .clipboard)
        model.apply(draft, fleet: [])
        XCTAssertEqual(model.origin, "EGTF")
        XCTAssertEqual(model.destination, "LFAT")
        XCTAssertEqual(model.scheduledDepartureDate, before)
        XCTAssertEqual(model.gate, "B2")
        XCTAssertEqual(model.aircraft.registration, "G-WXYZ")
        XCTAssertTrue(model.aircraftNeedsRegistering)
        XCTAssertEqual(model.importSummary, FlightDraft.Provenance.clipboard.summary)
    }

    func testTheFleetReadAfterTheImportGivesTheAircraft() {
        let fleet = [Aircraft(registration: "G-ABCD", type: "PA28", aircraft_identifier: "known"),
                     Aircraft(registration: "G-WXYZ", type: "SR22", aircraft_identifier: "other")]
        let model = FlightViewModel(flight: Flight.defaultFlight, mode: .create)
        let draft = FlightDraft(origin: "EGTF", destination: "LFAT", departure: nil,
                                registration: "GABCD", aircraftType: nil, provenance: .clipboard)
        model.apply(draft, fleet: [])
        model.matchAircraft(in: [fleet[1]])
        XCTAssertTrue(model.aircraftNeedsRegistering)
        model.matchAircraft(in: fleet)
        XCTAssertEqual(model.aircraft.aircraft_identifier, "known")

        // one picked by the user while the fleet was being read stays
        model.aircraft = fleet[1]
        model.matchAircraft(in: fleet)
        XCTAssertEqual(model.aircraft.aircraft_identifier, "other")
    }

    func testAMissingAirportStopsShowingOnceReplaced() {
        let model = FlightViewModel(flight: Flight.defaultFlight, mode: .edit)
        model.origin = "ZZZZ"
        model.missingAirports = ["ZZZZ"]
        XCTAssertEqual(model.stillMissingAirports, ["ZZZZ"])
        model.origin = "EGTF"
        XCTAssertEqual(model.stillMissingAirports, [])
    }

    func testTheDefaultAircraftIsNotRegistered() {
        let model = FlightViewModel(flight: Flight.defaultFlight, mode: .create)
        // no registration: the server refuses it as before, nothing is created
        XCTAssertFalse(model.aircraftNeedsRegistering)
    }
}
