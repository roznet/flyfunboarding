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
