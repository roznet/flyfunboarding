//  MIT License
//
//  Created on 12/03/2023 for flyfunboarding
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
import OSLog
import SwiftUI


@Observable
final class AirlineViewModel {
    var airline : Airline
    var bgColor = Color(red: 189.0/255.0, green: 144.0/255.0, blue: 71.0/255.0)
    var labelColor = Color(red: 255.0/255.0, green: 255.0/255.0, blue: 255.0/255.0)
    var textColor = Color(red: 0.0/255.0, green: 0.0/255.0, blue: 0.0/255.0)
    var customLabelEnabled : Bool = false
    var customLabel : String = "Boarding Group"

    var airlineName : String {
        get { return self.airline.airlineName }
        set {
            if newValue != self.airline.airlineName {
                self.airline = self.airline.with(newName: newValue)
            }
        }
    }
    var appleIdentifier : String {
        get { return self.airline.appleIdentifier }
    }
    
    var settings : Airline.Settings {
        get {
            return Airline.Settings(backgroundColor: self.bgColor,
                                    foregroundColor: self.textColor,
                                    labelColor: self.labelColor,
                                    customLabel: self.customLabel,
                                    customLabelEnabled: self.customLabelEnabled)
        }
        set {
            self.bgColor = newValue.backgroundColor
            self.textColor = newValue.foregroundcolor
            self.labelColor = newValue.labelColor
            self.customLabel = newValue.customLabel
            self.customLabelEnabled = newValue.customLabelEnabled
        }
    }
    
   
    init(airline : Airline) {
        self.airline = airline
    }
    
    /// The signed in airline, as saved on the device: `load` gets it from the server
    init() {
        airline = Settings.shared.currentAirline ?? Airline()
    }
    
    func load(remote : RemoteService) {
        guard Settings.shared.currentAirline != nil else { return }
        ErrorReporter.run {
            // If the session is over, RemoteService signs out
            let airline = try await remote.retrieveCurrentAirline()
            Logger.net.info("Retrieved airline \(airline.airlineIdentifier ?? "")")
            self.airline = airline
            self.retrieveSettings(remote: remote)
            try await remote.retrieveAndCheckCurrentAirlineKeys()
        }
    }
    func retrieveSettings(remote : RemoteService) {
        ErrorReporter.run {
            let settings = try await remote.retrieveAirlineSettings()
            self.settings = settings
            Settings.shared.currentAirlineSettings = settings
        }
    }
   
    func settingsChanged(remote : RemoteService) {
        Logger.ui.info("Settings changed")
        let settings = self.settings
        
        ErrorReporter.run {
            let got = try await remote.updateAirlineSettings(settings: settings)
            Settings.shared.currentAirlineSettings = got
            Logger.net.info("Updated settings \(got)")
        }
    }
    
    func updateAirline(remote : RemoteService){
        let name = self.airline.airlineName
        ErrorReporter.run {
            self.airline = try await remote.renameCurrentAirline(name: name)
        }
    }
    
}
