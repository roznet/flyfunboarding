//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import Foundation

/// Finding the aircraft an imported flight names (issue #24): registrations match ignoring
/// case, spaces and dashes, so `g-abcd`, `GABCD` and `G ABCD` are one aircraft. No match means
/// the flight creates its aircraft when it is saved, not before.
enum AircraftMatch {
    static func normalized(_ registration: String) -> String {
        return String(registration.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "\u{2013}" })
    }

    /// The first known aircraft with the same registration, or nil (also for an empty one)
    static func match<A>(_ registration: String?, in aircraft: [A], registrationOf: (A) -> String) -> A? {
        guard let registration else { return nil }
        let wanted = normalized(registration)
        if wanted.isEmpty { return nil }
        return aircraft.first { normalized(registrationOf($0)) == wanted }
    }

    static func match(_ registration: String?, in aircraft: [Aircraft]) -> Aircraft? {
        return match(registration, in: aircraft, registrationOf: { $0.registration })
    }
}
