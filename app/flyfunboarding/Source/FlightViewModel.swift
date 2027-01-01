//  MIT License
//
//  Created on 16/03/2023 for flyfunboarding
//
//  Copyright (c) 2023 Brice Rosenzweig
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
import SwiftUI

@Observable
final class FlightViewModel {
    typealias Mode = StandardEditButtons.Mode
    /// The airports picked are remembered, to suggest them for the next flight
    var origin : String { didSet { self.notice(airport: self.origin) } }
    var destination : String { didSet { self.notice(airport: self.destination) } }
    var scheduledDepartureDate : Date
    var aircraft : Aircraft
    var gate : String
    var flightNumber : String
    
    @ObservationIgnored private var matchAirport : MatchedAirport?
    /// Once a draft is in, the nearest-airport guess no longer overwrites the airports
    @ObservationIgnored private var draftApplied = false

    /// What the last import did, shown under the form
    var importSummary : String? = nil
    /// Imported airports the app's database doesn't know: the user picks one instead
    var missingAirports : [String] = []
    
    private func notice(airport icao : String) {
        if !icao.isEmpty {
            Settings.shared.notice(lastAirportIdent: icao)
        }
    }
    
    
    var mode : Mode
    
    var submitText : String {
        switch mode {
        case .create:
            return String(localized: "Schedule")
        case .edit:
            return String(localized: "Amend")
        }
    }
    
    private var originalFlight : Flight
    
    var flight : Flight {
        get {
            // an airport that didn't change keeps its time zone: the lookup may not know it
            var origin = originalFlight.origin
            origin.icao = self.origin
            var destination = originalFlight.destination
            destination.icao = self.destination
            return originalFlight.with(destination: destination,
                                       origin: origin,
                                       gate: self.gate,
                                       flightNumber: self.flightNumber,
                                       aircraft: aircraft,
                                       scheduledDepartureDate: self.scheduledDepartureDate)
        }
        set {
            self.originalFlight = newValue
            self.origin = newValue.origin.icao
            self.destination = newValue.destination.icao
            self.scheduledDepartureDate = newValue.scheduledDepartureDate
            self.gate = newValue.gate
            self.flightNumber = newValue.flightNumber
            self.aircraft = newValue.aircraft
        }
    }
    
    init(flight : Flight, mode : Mode) {
        self.originalFlight = flight
        self.origin = flight.origin.icao
        self.destination = flight.destination.icao
        self.scheduledDepartureDate = flight.scheduledDepartureDate
        self.aircraft = flight.aircraft
        self.gate = flight.gate
        self.flightNumber = flight.flightNumber
        self.mode = mode
        if mode == .create {
            let last = Settings.shared.lastAirportsIdent
            if let one = last.last {
                self.origin = one
                if let two = last.first, two != self.origin {
                    self.destination = two
                }
            }
        }
    }
    
    /// A new flight with no airport used before starts and ends at the airport nearest to
    /// the user
    @MainActor
    func suggestNearestAirport(lookup : AirportLookup) {
        guard self.mode == .create, Settings.shared.lastAirportsIdent.isEmpty, self.matchAirport == nil else { return }
        let match = MatchedAirport(lookup: lookup)
        self.matchAirport = match
        match.start() {
            matched in
            guard !self.draftApplied else { return }
            self.origin = matched
            self.destination = matched
        }
    }

    //MARK: - Starting from a draft (issue #24)

    /// The only place a `FlightDraft` reaches the form, whatever its source. What the draft
    /// doesn't have (a time, a registration) keeps what the form has. An aircraft the fleet
    /// doesn't know is new: it is created on the server when the flight is saved.
    func apply(_ draft : FlightDraft, fleet : [Aircraft]) {
        self.draftApplied = true
        if !draft.origin.isEmpty {
            self.origin = draft.origin
        }
        if !draft.destination.isEmpty {
            self.destination = draft.destination
        }
        if let departure = draft.departure {
            self.scheduledDepartureDate = departure
        }
        if let aircraft = draft.aircraft(from: fleet) {
            self.aircraft = aircraft
        }
        self.importSummary = draft.provenance.summary
        self.missingAirports = []
    }

    /// Replaces an aircraft still without identifier by the fleet's with the same registration.
    /// One the user picked in the meantime has an identifier and stays.
    func matchAircraft(in fleet : [Aircraft]) {
        guard self.aircraftNeedsRegistering,
              let known = AircraftMatch.match(self.aircraft.registration, in: fleet) else { return }
        self.aircraft = known
    }

    /// The missing airports the user hasn't replaced yet
    var stillMissingAirports : [String] {
        return self.missingAirports.filter { $0 == self.origin || $0 == self.destination }
    }

    /// Finds which of the two airports the app's database doesn't know, after an import
    @MainActor
    func checkAirports(lookup : AirportLookup) async {
        var missing : [String] = []
        for icao in [self.origin, self.destination] where !icao.isEmpty && !missing.contains(icao) {
            if await lookup.airport(icao: icao) == nil {
                missing.append(icao)
            }
        }
        self.missingAirports = missing
    }

    /// The aircraft to save the flight with: registered first if it is new. One with no
    /// registration is left as it is, so the server refuses it as today.
    var aircraftNeedsRegistering : Bool {
        return self.aircraft.aircraft_identifier == nil
            && !AircraftMatch.normalized(self.aircraft.registration).isEmpty
    }
}
