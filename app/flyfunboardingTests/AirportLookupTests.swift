//  MIT License
//
//  Created on 29/12/2026 for flyfunboarding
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
import CoreLocation
@testable import flyfunboarding

final class AirportLookupTests: XCTestCase {
    /// The test bundle has neither `airports.db` nor the time zone files: every lookup
    /// answers, with nothing, instead of waiting or crashing.
    func testLookupWithoutData() async {
        let lookup = AirportLookup(bundle: Bundle(for: AirportLookupTests.self))
        let airport = await lookup.airport(icao: "EGTF")
        XCTAssertNil(airport)
        let timeZone = await lookup.timeZone(icao: "EGTF")
        XCTAssertNil(timeZone)
        let coord = CLLocationCoordinate2D(latitude: 51.35, longitude: -0.56)
        let nearest = await lookup.nearest(to: coord)
        XCTAssertNil(nearest)
        let matching = await lookup.matching("EG", near: coord)
        XCTAssertTrue(matching.isEmpty)
    }

    /// The files the app ships: rzflight can read this `airports.db`, and the time zones match.
    /// Skipped with CI's empty stand-ins.
    func testRealData() async throws {
        for (name, ext) in [("airports", "db"), ("combined-shapefile", "shp")] {
            // CI's first build may not copy the empty airports.db at all
            guard let url = Bundle.main.url(forResource: name, withExtension: ext),
                  let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0
            else { throw XCTSkip("no real \(name).\(ext) in this build") }
        }
        let lookup = AirportLookup.shared
        let toussus = CLLocationCoordinate2D(latitude: 48.7489, longitude: 2.1107)
        let nearest = await lookup.nearest(to: toussus)
        XCTAssertEqual(nearest?.icao, "LFPN")
        for search in ["EGTF", "Fairoaks"] {
            let found = await lookup.matching(search, near: toussus)
            XCTAssertTrue(found.contains { $0.icao == "EGTF" }, search)
        }
        for (icao, zone) in [("EGTF", "Europe/London"), ("LFPN", "Europe/Paris"),
                             ("LSGS", "Europe/Zurich"), ("KSFO", "America/Los_Angeles")] {
            let timeZone = await lookup.timeZone(icao: icao)
            XCTAssertEqual(timeZone?.identifier, zone, icao)
        }
    }

    /// Amending a flight keeps the time zone of an airport the app no longer lists (4.0 has
    /// fewer than 3.1), unless that airport is changed
    @MainActor
    func testAmendingKeepsTimeZone() {
        var flight = Flight.defaultFlight
        flight.origin = Flight.ICAO(icao: "YSBK")
        flight.origin.timezone = TimeZone(identifier: "Australia/Sydney")
        flight.destination = Flight.ICAO(icao: "YMMB")
        flight.destination.timezone = TimeZone(identifier: "Australia/Melbourne")
        let model = FlightViewModel(flight: flight, mode: .edit)
        model.gate = "7"
        model.destination = "LFAT"
        XCTAssertEqual(model.flight.gate, "7")
        XCTAssertEqual(model.flight.origin.timezoneIdentifier, "Australia/Sydney")
        XCTAssertEqual(model.flight.destination.icao, "LFAT")
        XCTAssertNil(model.flight.destination.timezoneIdentifier)
    }

    /// Changing an airport forgets its time zone, so a flight is never sent with the time
    /// zone of the airport it had before
    func testChangingAirportForgetsTimeZone() {
        var airport = Flight.ICAO(icao: "EGTF")
        airport.timezone = TimeZone(identifier: "Europe/London")
        airport.icao = "EGTF"
        XCTAssertEqual(airport.timezoneIdentifier, "Europe/London")
        airport.icao = "LFPB"
        XCTAssertNil(airport.timezoneIdentifier)
    }
}
