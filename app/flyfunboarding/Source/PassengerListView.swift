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
import Contacts
import OSLog
import UniformTypeIdentifiers

struct PassengerListView: View {
    
    
    @State var showPicker = false
    @State private var isPickingFile = false
    /// The CSV read, shown before anything is added
    @State private var importPreview : IdentifiedPreview? = nil
    @State private var importError : String? = nil
    @Environment(\.remoteService) private var remote
    @State var passengerListViewModel = PassengerListViewModel(passengers: [])
    
    var body: some View {
        ZStack {
            ContactPicker(isPresented: $showPicker, onSelect: selectedContact)
            NavigationStack {
                List(passengerListViewModel.passengers) { passenger in
                    NavigationLink(value: passenger) {
                        PassengerRowView(passenger: passenger,highlightName: false)
                            .padding(.bottom)
                    }
                }
                .standardNavigationDestinations()
                .standardNavigationBarTitle("Passengers")
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        Button(action: { self.isPickingFile = true }) {
                            Label("Import", systemImage: "square.and.arrow.down")
                        }
                        Button(action:add) {
                            Label("Add", systemImage: "plus.circle")
                                .labelStyle(.titleAndIcon)
                        }
                    }
                }
            }
            .padding(.top)
            .onAppear{
                self.passengerListViewModel.retrievePassengers(remote: remote)
            }
            // the people CSV that flyfun-forms exports: only first and last names are read
            .fileImporter(isPresented: $isPickingFile,
                          allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
                self.read(file: result)
            }
            .sheet(item: $importPreview) { item in
                PassengerImportView(preview: item.preview) { names in
                    self.passengerListViewModel.importNames(names, remote: remote)
                }
            }
            .alert("Import Failed", isPresented: Binding(get: { self.importError != nil },
                                                         set: { if !$0 { self.importError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: self.importError ?? "")
            }
        }
    }
    
    func add() {
        self.showPicker = true
    }

    /// Reads the names, never the rest of the file, and shows what an import would do
    private func read(file result : Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let names = try PassengerCSV.names(from: try Data(contentsOf: url))
            // compared with the passengers on the server now, not the list as last loaded
            ErrorReporter.run {
                let existing = try await self.remote.retrievePassengerList()
                do {
                    self.importPreview = IdentifiedPreview(preview: try PassengerCSV.preview(
                        names, existingNames: existing.map { $0.formattedName }))
                } catch {
                    self.importError = error.localizedDescription
                }
            }
        } catch {
            self.importError = error.localizedDescription
        }
    }

    /// `.sheet(item:)` wants an Identifiable; one preview at a time
    private struct IdentifiedPreview : Identifiable {
        let id = UUID()
        let preview : PassengerCSV.Preview
    }
    
    func selectedContact(_ contact : CNContact) {
        let passenger = Passenger(contact: contact)
        self.passengerListViewModel.add(passenger: passenger, remote: remote) {
            _ in
        }
    }
}

struct PassengerListView_Previews: PreviewProvider {
    static var previews: some View {
        PassengerListView(passengerListViewModel: PassengerListViewModel(passengers: Samples.passengers, syncWithRemote: false)).previewEnvironment()
    }
}
