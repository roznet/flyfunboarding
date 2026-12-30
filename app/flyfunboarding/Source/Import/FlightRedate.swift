//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import Foundation

/// Re-dating a previous flight for "start from a previous flight" (issue #24), the rule of
/// flyfun-forms (`Flight.nextOccurrence`, designs/flight-import.md "Re-dating a previous
/// flight"), for a departure only since Boarding has no arrival time.
///
/// The **time of day** is kept, read in the origin's zone when known and UTC otherwise ("the
/// 09:00 out of EGTF", not "the 08:00Z"); today if that time is still ahead of `now`, else
/// tomorrow. Across a DST change the wall-clock time is kept, not the UTC one.
enum FlightRedate {
    static func nextDeparture(after departure: Date, now: Date = Date(), zone: TimeZone? = nil) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? .gmt

        let timeOfDay = calendar.dateComponents([.hour, .minute], from: departure)
        var candidate = calendar.dateComponents([.year, .month, .day], from: now)
        candidate.hour = timeOfDay.hour
        candidate.minute = timeOfDay.minute
        candidate.second = 0

        guard var next = calendar.date(from: candidate) else { return departure }
        if next <= now {
            // Calendar keeps the wall-clock time when adding a day, over a DST change too
            next = calendar.date(byAdding: .day, value: 1, to: next) ?? next
        }
        return next
    }
}
