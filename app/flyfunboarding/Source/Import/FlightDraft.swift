//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import Foundation
import RZFlight

/// What every way of starting a new flight produces (issue #24), as flyfun-forms'
/// `FlightDraft` (designs/flight-import.md): FlyFun Weather, a flight plan on the clipboard,
/// a previous flight. `FlightViewModel.apply(_:fleet:)` is the only place that writes it
/// into the form, so a new source never touches the form.
///
/// Only what a boarding pass needs: the two airports, the departure and the aircraft. No
/// arrival time (the pass has none) and nothing about people.
struct FlightDraft : Equatable {
    enum Provenance : Equatable {
        case weather
        case clipboard
        case previousFlight

        /// Shown once the draft is in the form
        var summary : String {
            switch self {
            case .weather:
                return String(localized: "Imported from FlyFun Weather")
            case .clipboard:
                return String(localized: "Imported from the clipboard")
            case .previousFlight:
                return String(localized: "Copied from a previous flight")
            }
        }
    }

    var origin : String
    var destination : String
    /// nil when the source had no usable time: the form keeps the one it has
    var departure : Date?
    var registration : String?
    var aircraftType : String?
    var provenance : Provenance

    /// ICAO codes upper case, trimmed; an empty or missing one stays empty
    static func icao(_ code : String?) -> String {
        return (code ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private static func nonEmpty(_ value : String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

// MARK: - From FlyFun Weather

extension FlightDraft {
    /// A flight exported by weather (`WeatherImportService.exportFlight`)
    init(_ exchange : FlightExchange) {
        self.origin = Self.icao(exchange.route.departure)
        self.destination = Self.icao(exchange.route.destination)
        self.departure = exchange.route.departureTime
        self.registration = Self.nonEmpty(exchange.aircraft?.registration)
        self.aircraftType = Self.nonEmpty(exchange.aircraft?.type) ?? Self.nonEmpty(exchange.route.aircraftType)
        self.provenance = .weather
    }
}

// MARK: - From a flight plan

extension FlightDraft {
    /// An ICAO flight plan, `(FPL-...)`, read with RZFlight's parser. nil when the text holds
    /// none. The parser composes field 13 and `DOF/` into the departure. Without `DOF/` (today
    /// implied) the field 13 time is the next one from `now`, in UTC. With only a `DOF/` the day
    /// is kept at the time already in the form, which the user corrects.
    init?(flightPlan text : String, keepingTimeOf current : Date, now : Date = Date()) {
        guard let plan = ICAOFlightPlanParser.parse(text) else { return nil }
        self.init(plan, keepingTimeOf: current, now: now)
    }

    init(_ plan : ICAOFlightPlan, keepingTimeOf current : Date, now : Date = Date()) {
        self.origin = Self.icao(plan.route.departure)
        self.destination = Self.icao(plan.route.destination)
        if let departure = plan.route.departureTime {
            self.departure = departure
        } else if let day = plan.dateOfFlight {
            self.departure = Self.date(day, atTimeOf: current)
        } else if let time = plan.departureTimeUTC {
            self.departure = Self.nextUTC(hour: time.hour, minute: time.minute, now: now)
        } else {
            self.departure = nil
        }
        // field 7 can be a callsign: REG/ in field 18 is the registration when there is one
        self.registration = Self.nonEmpty(plan.otherInfo["REG"]) ?? Self.nonEmpty(plan.aircraftRegistration)
        self.aircraftType = Self.nonEmpty(plan.aircraftType) ?? Self.nonEmpty(plan.route.aircraftType)
        self.provenance = .clipboard
    }

    /// The next `hour:minute` UTC from `now`: today if still ahead, else tomorrow
    static func nextUTC(hour : Int, minute : Int, now : Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var components = calendar.dateComponents([.year, .month, .day], from: now)
        components.hour = hour
        components.minute = minute
        guard let today = calendar.date(from: components) else { return nil }
        return FlightRedate.nextDeparture(after: today, now: now, zone: .gmt)
    }

    /// The UTC day of `day` at the UTC time of day of `time`
    static func date(_ day : Date, atTimeOf time : Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var components = calendar.dateComponents([.year, .month, .day], from: day)
        let clock = calendar.dateComponents([.hour, .minute], from: time)
        components.hour = clock.hour
        components.minute = clock.minute
        return calendar.date(from: components)
    }
}

// MARK: - From a previous flight

extension FlightDraft {
    /// The same airports and aircraft, at the same time of day in the origin's zone, today if
    /// that is still ahead of `now`, else tomorrow (`FlightRedate`). The zone is the origin's
    /// as the pass shows it; UTC when unknown.
    init(repeating flight : Flight, now : Date = Date(), zone : TimeZone? = nil) {
        self.origin = Self.icao(flight.origin.icao)
        self.destination = Self.icao(flight.destination.icao)
        self.departure = FlightRedate.nextDeparture(after: flight.scheduledDepartureDate, now: now,
                                                    zone: zone ?? flight.origin.timezone)
        self.registration = Self.nonEmpty(flight.aircraft.registration)
        self.aircraftType = Self.nonEmpty(flight.aircraft.type)
        self.provenance = .previousFlight
    }

    /// The aircraft the flight will use: a known one with the same registration (ignoring case,
    /// spaces and dashes), else a new one, created on the server only when the flight is
    /// saved. nil when the draft names no registration: the form keeps its aircraft.
    func aircraft(from fleet : [Aircraft]) -> Aircraft? {
        guard let registration = self.registration else { return nil }
        if let known = AircraftMatch.match(registration, in: fleet) {
            return known
        }
        if AircraftMatch.normalized(registration).isEmpty {
            return nil
        }
        // saved as written, upper case, without spaces ("g abcd" -> "GABCD", dashes kept)
        let cleaned = String(registration.uppercased().filter { !$0.isWhitespace })
        return Aircraft(registration: cleaned, type: self.aircraftType ?? "")
    }
}
