//  MIT License
//
//  Created on 29/03/2023 for flyfunboarding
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
import CoreLocation
import OSLog
import RZFlight


@Observable
final class MatchedAirport {
    class LocationRequest : NSObject, CLLocationManagerDelegate {
        var locationManager : CLLocationManager = CLLocationManager()
        var cb : (CLLocationCoordinate2D) -> Void = { _ in }
        
        func start(callback : @escaping (CLLocationCoordinate2D) -> Void) {
            locationManager.delegate = self
            self.cb = callback
            self.locationManager.desiredAccuracy = kCLLocationAccuracyReduced
            self.locationManager.requestWhenInUseAuthorization()
            locationManager.requestLocation()
        }
        
        func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
            guard let first = locations.first else { return }
            cb(first.coordinate)
        }
        
        func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
            Logger.ui.info("Failed to get location, ignoring \(error.localizedDescription)")
        }
    }
    
    var suggestions : [Airport] = []
    
    /// Where the user is, or was last seen: suggestions are the nearest first
    var coord : CLLocationCoordinate2D
    @ObservationIgnored private let lookup : AirportLookup
    @ObservationIgnored private var locationRequest : LocationRequest? = nil
    /// The search whose answer is shown: an answer to an older one is dropped
    @ObservationIgnored private var lastSearch : Int = 0
    
    /// Cheap, as SwiftUI may create it on each update of a view: `start` asks for the location
    init(lookup : AirportLookup) {
        self.lookup = lookup
        self.coord = CLLocationCoordinate2D(latitude: Settings.shared.lastLatitude,
                                            longitude: Settings.shared.lastLongitude)
    }
    
    /// Asks for the user's location once; `nearest` gets the code of the airport nearest to it
    @MainActor
    func start(nearest : @escaping @MainActor (String) -> Void = { _ in }) {
        guard self.locationRequest == nil else { return }
        let request = LocationRequest()
        self.locationRequest = request
        let lookup = self.lookup
        request.start() {
            c in
            Task { @MainActor in
                self.coord = c
                Settings.shared.lastLatitude = c.latitude
                Settings.shared.lastLongitude = c.longitude
                if let found = await lookup.nearest(to: c) {
                    nearest(found.icao)
                }
            }
        }
    }
    
    @MainActor
    func autocomplete(_ text : String) {
        self.lastSearch += 1
        let search = self.lastSearch
        let coord = self.coord
        let lookup = self.lookup
        Task { @MainActor in
            let found = await lookup.matching(text, near: coord)
            if search == self.lastSearch {
                self.suggestions = found
            }
        }
    }
}
