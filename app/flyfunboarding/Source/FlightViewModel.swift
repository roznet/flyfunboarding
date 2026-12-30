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
            return originalFlight.with(destination: Flight.ICAO(icao: self.destination),
                                       origin: Flight.ICAO(icao: self.origin),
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
            self.origin = matched
            self.destination = matched
        }
    }
}
