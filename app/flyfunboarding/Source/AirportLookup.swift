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

import Foundation
import CoreLocation
import OSLog
import FMDB
import RZFlight
import RZExternalUniversal

/// Airports and their time zones, from the files in the app (`airports.db` and the
/// `combined-shapefile` time zone boundaries), without network.
///
/// Loading takes a few seconds (the time zone file is about 100 MB), so it starts at launch
/// and every lookup waits until it is done: a lookup made early gets the right answer late,
/// not a missing one. An actor, so that the database is used by one lookup at a time.
actor AirportLookup {
    static let shared = AirportLookup(bundle: .main)

    /// Not Sendable (FMDB, RZShapeFile) but only the actor uses it once loaded
    private struct Loaded : @unchecked Sendable {
        let db : FMDatabase?
        let known : KnownAirports?
        let timeZones : RZShapeFile?
    }
    private let loading : Task<Loaded, Never>

    init(bundle : Bundle) {
        let databaseUrl = bundle.url(forResource: "airports", withExtension: "db")
        let shapePath = bundle.url(forResource: "combined-shapefile", withExtension: "shp")?.path
        self.loading = Task.detached(priority: .utility) {
            var db : FMDatabase? = nil
            var known : KnownAirports? = nil
            if let databaseUrl = databaseUrl {
                let opened = FMDatabase(url: databaseUrl)
                if opened.open() {
                    db = opened
                    known = KnownAirports(db: opened)
                }
            }
            var timeZones : RZShapeFile? = nil
            if let shapePath = shapePath {
                timeZones = RZShapeFile(base: (shapePath as NSString).deletingPathExtension)
            }
            if db == nil || timeZones == nil {
                // a build without python/airports.db or python/timezones: nothing is found
                Logger.app.error("Airports missing: database \(db != nil), time zones \(timeZones != nil)")
            }else{
                Logger.app.info("Airports loaded")
            }
            return Loaded(db: db, known: known, timeZones: timeZones)
        }
    }

    private var data : Loaded {
        get async { await self.loading.value }
    }

    func airport(icao : String) async -> Airport? {
        guard let db = await self.data.db else { return nil }
        return try? Airport(db: db, ident: icao)
    }

    /// The time zone at the airport, nil if the airport or the time zone files are missing
    func timeZone(icao : String) async -> TimeZone? {
        let data = await self.data
        guard let db = data.db,
              let timeZones = data.timeZones,
              let airport = try? Airport(db: db, ident: icao)
        else { return nil }
        let index = timeZones.indexSet(forShapeContaining: airport.coord)
        guard let name = timeZones.values(for: index).first?["tzid"] as? String else { return nil }
        return TimeZone(identifier: name)
    }

    func nearest(to coord : CLLocationCoordinate2D) async -> Airport? {
        return await self.data.known?.nearestAirport(coord: coord)
    }

    /// Airports whose code or name match `needle`, nearest to `coord` first
    func matching(_ needle : String, near coord : CLLocationCoordinate2D, count : Int = 20) async -> [Airport] {
        return await self.data.known?.nearestMatching(coord: coord, needle: needle, count: count) ?? []
    }

    /// The flight with the time zone of its origin and destination, as the server wants
    /// them for the boarding pass. Waits for the files to be loaded, a few seconds at most
    /// after launch. An airport the lookup doesn't know keeps the zone it has: none if its
    /// code was changed.
    func withTimeZones(_ flight : Flight) async -> Flight {
        var rv = flight
        if let origin = await self.timeZone(icao: flight.origin.icao) {
            rv.origin.timezone = origin
        }
        if let destination = await self.timeZone(icao: flight.destination.icao) {
            rv.destination.timezone = destination
        }
        return rv
    }
}
