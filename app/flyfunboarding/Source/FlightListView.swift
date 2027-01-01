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



import SwiftUI
import UIKit
import RZFlight
import RZData
import FlyFunFlight

struct FlightListView: View {
    
    @Environment(\.remoteService) private var remote
    @Environment(DataChanges.self) private var changes
    @State var flightListViewModel = FlightListViewModel(flights: [])
    @State private var navPath = NavigationPath()
    @Environment(\.airportLookup) private var airportLookup
    @Environment(FlyFunAccount.self) private var flyfun
    @Environment(\.scenePhase) private var scenePhase
    @State private var isPickingWeatherFlight = false
    @State private var isPickingPreviousFlight = false
    /// What a picker sheet gave: used once the sheet is gone, as a push while it closes can be lost
    @State private var pickedDraft : FlightDraft? = nil
    @State private var pickedFlight : Flight? = nil
    @State private var importError : String? = nil
    /// Checked without reading the text: the text is read only when the user picks it
    @State private var clipboardHasText = false

    /// A flight to create, from scratch or from an import
    private struct NewFlight : Hashable {
        let id = UUID()
        let flight : Flight
        let draft : FlightDraft?

        static func == (lhs : NewFlight, rhs : NewFlight) -> Bool { return lhs.id == rhs.id }
        func hash(into hasher : inout Hasher) { hasher.combine(self.id) }
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            List(flightListViewModel.flights) { flight in
                NavigationLink(value: flight) {
                    FlightRowView(flight: flight)
                }
            }
            .standardNavigationDestinations()
            .navigationDestination(for: NewFlight.self) { new in
                FlightEditView(flight: new.flight, mode: .create, draft: new.draft, tickets: [], syncWithRemote: false)
            }
            .standardNavigationBarTitle("Flights")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    self.importMenu
                    Button(action: { self.add() }) {
                        Label("Add", systemImage: "plus.circle")
                            .labelStyle(.titleAndIcon)
                    }
                }
            }
        }
        .padding(.top)
        .onAppear {
            flightListViewModel.retrieveFlights(remote: remote)
            self.clipboardHasText = UIPasteboard.general.hasStrings
        }
        // a plan copied in another app: hasStrings doesn't read the text, nor ask to paste
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                self.clipboardHasText = UIPasteboard.general.hasStrings
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
            self.clipboardHasText = UIPasteboard.general.hasStrings
        }
        .sheet(isPresented: $isPickingWeatherFlight, onDismiss: {
            if let draft = self.pickedDraft {
                self.pickedDraft = nil
                self.add(draft: draft)
            }
        }) {
            if let session = self.flyfun.session {
                WeatherFlightPickerView(baseURL: self.flyfun.weatherUrl, session: session) { exchange in
                    self.pickedDraft = FlightDraft(exchange)
                }
            }
        }
        .sheet(isPresented: $isPickingPreviousFlight, onDismiss: {
            if let previous = self.pickedFlight {
                self.pickedFlight = nil
                self.repeatFlight(previous)
            }
        }) {
            NavigationStack {
                FlightPicker(flight: Binding(get: { self.flightListViewModel.guessNextFlight() },
                                             set: { previous in self.pickedFlight = previous })) {
                    self.isPickingPreviousFlight = false
                }
            }
        }
        .alert("Import Failed", isPresented: Binding(get: { self.importError != nil },
                                                     set: { if !$0 { self.importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: self.importError ?? "")
        }
        .onChange(of: changes.flights) {
            flightListViewModel.retrieveFlights(remote: remote)
        }
    }
    
    /// Opens the form of a new flight, filled from `draft` when there is one
    private func add(_ flight : Flight? = nil, draft : FlightDraft? = nil) {
        self.navPath.append(NewFlight(flight: flight ?? self.flightListViewModel.guessNextFlight(), draft: draft))
    }

    /// Where a new flight can start from (#24), besides by hand. Each source gives a
    /// `FlightDraft`, which only `FlightViewModel.apply` writes into the form.
    private var importMenu : some View {
        Menu {
            Button(action: { self.isPickingWeatherFlight = true }) {
                Label("FlyFun Weather", systemImage: "cloud.sun")
            }
            .disabled(!self.flyfun.isSignedIn)
            Button(action: self.importClipboard) {
                Label("Flight plan on the clipboard", systemImage: "doc.on.clipboard")
            }
            .disabled(!self.clipboardHasText)
            Button(action: { self.isPickingPreviousFlight = true }) {
                Label("A previous flight", systemImage: "clock.arrow.circlepath")
            }
            if !self.flyfun.isSignedIn {
                Text("Sign in with FlyFun in Settings to import from Weather")
            }
        } label: {
            Label("Import", systemImage: "square.and.arrow.down")
        }
    }

    /// The clipboard is read only here, when the user asked for it
    private func importClipboard() {
        let flight = self.flightListViewModel.guessNextFlight()
        guard let text = UIPasteboard.general.string,
              let draft = FlightDraft(flightPlan: text, keepingTimeOf: flight.scheduledDepartureDate)
        else {
            self.importError = String(localized: "No ICAO flight plan on the clipboard")
            return
        }
        self.add(flight, draft: draft)
    }

    /// Re-dated in the origin's zone: the one saved with the flight, else the offline lookup's
    private func repeatFlight(_ previous : Flight) {
        ErrorReporter.run {
            var zone = previous.origin.timezone
            if zone == nil {
                zone = await self.airportLookup.timeZone(icao: previous.origin.icao)
            }
            self.add(draft: FlightDraft(repeating: previous, zone: zone))
        }
    }
}

struct FlightListView_Previews: PreviewProvider {
    static var previews: some View {
        let sample = Samples.flights
        FlightListView(flightListViewModel: FlightListViewModel(flights: sample, syncWithRemote: false)).previewEnvironment()
    }
}
