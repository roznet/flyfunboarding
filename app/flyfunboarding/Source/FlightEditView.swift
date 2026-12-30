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



import SwiftUI
import UIKit
import OSLog
import RZFlight
import FlyFunFlight

struct FlightEditView: View {
    @Environment(\.remoteService) private var remote
    @Environment(DataChanges.self) private var changes
    @Environment(\.airportLookup) private var airportLookup
    @State var flightModel : FlightViewModel
    @State var ticketListViewModel : TicketListViewModel
    @Environment(\.dismiss) var dismiss
    @State private var isPresentingConfirm : Bool = false
    @Environment(\.isEnabled) private var isEnabled;
    @Environment(FlyFunAccount.self) private var flyfun
    @Environment(\.scenePhase) private var scenePhase

    /// Time zones of the two airports, from the offline lookup, for the departure field
    @State private var originZoneId : String? = nil
    @State private var destinationZoneId : String? = nil
    @State private var isPickingWeatherFlight = false
    @State private var isPickingPreviousFlight = false
    /// Read on appear without reading the text: the text is read only when the user picks it
    @State private var clipboardHasText = false
    
    init(flight: Flight,
         mode: FlightViewModel.Mode,
         tickets: [Ticket] = [],
         syncWithRemote: Bool = true,
         editIsDisabled: Bool = false){
        _flightModel = State(initialValue: FlightViewModel(flight: flight, mode: mode))
        _ticketListViewModel = State(initialValue: TicketListViewModel(tickets: tickets, flight: flight, syncWithRemote: syncWithRemote))
    }
    var body: some View {
        VStack {
            ScrollView {
                VStack {
                    if self.flightModel.mode == .create {
                        self.importMenu
                    }
                    if let summary = self.flightModel.importSummary {
                        Text(summary)
                            .standardInfo()
                    }
                    ForEach(self.flightModel.stillMissingAirports, id: \.self) { icao in
                        Text("\(icao) isn't in the app's list of airports. Pick the airport to use instead.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    AircraftField(aircraft: $flightModel.aircraft)
                        .disabled(self.flightModel.mode == .edit)
                    // the departure as an instant, entered in the origin's zone by default (#24)
                    VStack(alignment: .trailing) {
                        FlightDateTimeField(end: .departure,
                                            instant: $flightModel.scheduledDepartureDate,
                                            preferredTimeZoneId: originZoneId,
                                            timeZoneIds: [originZoneId, destinationZoneId].compactMap { $0 })
                    }
                    .labeledContentStyle(UnsqueezedLabeledContentStyle())
                    // the field adopts a zone once: a new origin (import, swap) starts it again
                    .id(originZoneId)
                    if self.flightModel.mode == .create {
                        HStack {
                            VStack {
                                AirportField(labelText: "Departure", icao: $flightModel.origin)
                                AirportField(labelText: "Destination", icao: $flightModel.destination)
                            }
                            Button(action: swapAirports){
                                Image(systemName: "arrow.up.arrow.down")
                                    .resizable()
                                    .frame(width: 20,height: 20)
                            }
                        }
                    }else{
                        AirportField(labelText: "Departure", icao: $flightModel.origin)
                        AirportField(labelText: "Destination", icao: $flightModel.destination)
                    }
                    HStack {
                        Text("Gate")
                            .standardFieldLabel()
                        TextField("Gate", text: $flightModel.gate)
                            .standardStyle()
                            .withClearButton()
                    }
                    HStack {
                        Text("Flight Number")
                            .standardFieldLabel()
                        TextField("Flight Number", text: $flightModel.flightNumber)
                            .standardStyle()
                            .withClearButton()
                        
                    }
                }
            }.padding(.horizontal)
        
            if isEnabled {
                StandardEditButtons(mode: self.flightModel.mode,
                                    submit: self.flightModel.submitText,
                                    delete: String(localized: "Delete"),
                                    submitAction: scheduleOrAmend,
                                    deleteAction: delete)
                if self.ticketListViewModel.tickets.count > 0 {
                    List() {
                        Section("Tickets") {
                            ForEach(self.ticketListViewModel.tickets) { ticket in
                                NavigationLink(value: ticket){
                                    TicketRowView(ticket: ticket)
                                }
                            }
                        }
                    }
                }
            }
            Spacer()
        }
        
        .onAppear() {
            self.ticketListViewModel.retrieveTickets(remote: remote)
            self.flightModel.suggestNearestAirport(lookup: airportLookup)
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
        .task(id: "\(flightModel.origin)-\(flightModel.destination)") {
            // as saved: an airport the lookup doesn't know keeps the zone the flight has
            let zoned = await self.airportLookup.withTimeZones(self.flightModel.flight)
            self.originZoneId = zoned.origin.timezoneIdentifier
            self.destinationZoneId = zoned.destination.timezoneIdentifier
        }
        .sheet(isPresented: $isPickingWeatherFlight) {
            if let session = self.flyfun.session {
                WeatherFlightPickerView(baseURL: self.flyfun.weatherUrl, session: session) { exchange in
                    self.apply(FlightDraft(exchange))
                }
            }
        }
        .sheet(isPresented: $isPickingPreviousFlight) {
            NavigationStack {
                FlightPicker(flight: Binding(get: { self.flightModel.flight },
                                             set: { previous in self.repeatFlight(previous) })) {
                    self.isPickingPreviousFlight = false
                }
            }
        }
        .onChange(of: changes.tickets) {
            self.ticketListViewModel.retrieveTickets(remote: remote)
        }
    }
    @MainActor
    private func remoteCompletion(flight f : Flight, mode : FlightViewModel.Mode) {
        // update in case we get a new identifier
        Logger.ui.info( mode == .edit ? "Amended \(f)" : "Scheduled \(f)")
        self.flightModel.flight = f
        self.flightModel.mode = .edit
        self.changes.flightsChanged()
    }
    func swapAirports() {
        let save = self.flightModel.origin
        self.flightModel.origin = self.flightModel.destination
        self.flightModel.destination = save
    }
    /// Where a new flight can start from (#24). Each source gives a `FlightDraft`, which only
    /// `FlightViewModel.apply` writes into the form; by hand is the form itself.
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
        .buttonStyle(.borderedProminent)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// The clipboard is read only here, when the user asked for it
    private func importClipboard() {
        guard let text = UIPasteboard.general.string,
              let draft = FlightDraft(flightPlan: text, keepingTimeOf: self.flightModel.scheduledDepartureDate)
        else {
            self.flightModel.importSummary = String(localized: "No ICAO flight plan on the clipboard")
            return
        }
        self.apply(draft)
    }

    /// Re-dated in the origin's zone: the one saved with the flight, else the offline lookup's
    private func repeatFlight(_ previous : Flight) {
        ErrorReporter.run {
            var zone = previous.origin.timezone
            if zone == nil {
                zone = await self.airportLookup.timeZone(icao: previous.origin.icao)
            }
            self.apply(FlightDraft(repeating: previous, zone: zone))
        }
    }

    /// The aircraft list is read for each import, so a registration matches the fleet as it is.
    /// If it can't be read the import still lands; saving reads it again before registering.
    private func apply(_ draft : FlightDraft) {
        ErrorReporter.run {
            var fleet : [Aircraft] = []
            do {
                fleet = try await self.remote.retrieveAircraftList()
            } catch {
                Logger.ui.error("Import without the aircraft list: \(error)")
            }
            self.flightModel.apply(draft, fleet: fleet)
            await self.flightModel.checkAirports(lookup: self.airportLookup)
        }
    }

    func scheduleOrAmend() {
        let flight = self.flightModel.flight
        let mode = self.flightModel.mode
        let registerAircraft = mode == .create && self.flightModel.aircraftNeedsRegistering
        ErrorReporter.run {
            var toSave = flight
            if registerAircraft {
                // an imported aircraft the fleet didn't have: created now, not at the import
                // unless the fleet has it after all: the import goes on when it can't read the list
                let fleet = try await self.remote.retrieveAircraftList()
                let registered : Aircraft
                if let known = AircraftMatch.match(toSave.aircraft.registration, in: fleet) {
                    registered = known
                } else {
                    registered = try await self.remote.registerAircraft(aircraft: toSave.aircraft)
                }
                // the form keeps it: if saving the flight fails, a retry doesn't register again
                self.flightModel.aircraft = registered
                toSave = toSave.with(aircraft: registered)
                self.changes.aircraftChanged()
            }
            // the time zones are what the boarding pass shows the times in
            let newFlight = await self.airportLookup.withTimeZones(toSave)
            switch mode {
            case .edit:
                self.remoteCompletion(flight: try await self.remote.amendFlight(flight: newFlight), mode: .edit)
            case .create:
                self.remoteCompletion(flight: try await self.remote.scheduleFlight(flight: newFlight.asNewFlight), mode: .create)
            }
        }
    }
    
    func delete() {
        Logger.ui.info("Delete flight")
        let flight = self.flightModel.flight
        ErrorReporter.run {
            try await self.remote.deleteFlight(flight: flight)
            // the server deletes the flight's tickets too
            self.changes.flightsChanged()
            self.changes.ticketsChanged()
            self.dismiss()
        }
    }
}

/// `FlightDateTimeField` is made for a `Form`: in a plain stack its hour menu wraps
private struct UnsqueezedLabeledContentStyle : LabeledContentStyle {
    func makeBody(configuration : Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            configuration.content.fixedSize()
        }
    }
}

struct FlightEditView_Previews: PreviewProvider {
    static var previews: some View {
        let flights = Samples.flights
        let tickets = Samples.tickets
        Group {
            FlightEditView(flight: flights[0], mode: .edit, tickets: tickets, syncWithRemote: false)
            
            FlightEditView(flight: flights[0], mode: .create, tickets: [], syncWithRemote: false)
        }
        .previewEnvironment()
    }
}
