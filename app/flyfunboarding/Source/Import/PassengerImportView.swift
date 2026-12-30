//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import SwiftUI

/// The preview of a people CSV before it is imported (issue #24): who will be added, and who is
/// already a passenger and skipped. Only names are shown, as only names were read.
struct PassengerImportView: View {
    let preview : PassengerCSV.Preview
    let onImport : ([ImportedName]) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if self.preview.new.isEmpty {
                    Text("Everyone in the file is already a passenger.")
                } else {
                    Section("To add") {
                        ForEach(self.preview.new, id: \.self) { name in
                            Text(verbatim: name.formattedName)
                        }
                    }
                }
                if !self.preview.existing.isEmpty {
                    Section("Already there, skipped") {
                        ForEach(self.preview.existing, id: \.self) { name in
                            Text(verbatim: name.formattedName)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .standardNavigationBarTitle("Import Passengers")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { self.dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add \(self.preview.new.count)") {
                        self.onImport(self.preview.new)
                        self.dismiss()
                    }
                    .disabled(self.preview.new.isEmpty)
                }
            }
        }
    }
}

struct PassengerImportView_Previews: PreviewProvider {
    static var previews: some View {
        PassengerImportView(preview: PassengerCSV.Preview(
            new: [ImportedName(firstName: "Ann", lastName: "Sample")],
            existing: [ImportedName(firstName: "Bob", lastName: "Example")])) { _ in }
            .previewEnvironment()
    }
}
