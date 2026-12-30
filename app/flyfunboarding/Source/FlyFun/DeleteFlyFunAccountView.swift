//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import SwiftUI

/// "Delete FlyFun account" on the account screen (#25): the account of all the FlyFun apps, not
/// the airline's data ("Delete Airline"). Says what goes before anything is sent, and shows a
/// failure here, next to the button.
struct DeleteFlyFunAccountView : View {
    @Environment(AccountModel.self) private var account
    @Environment(FlyFunAccount.self) private var flyfun
    @Environment(\.remoteService) private var remote

    @Binding var deleting : Bool
    @State var isPresentingConfirm : Bool = false
    @State var failure : String? = nil
    let onDeleted : () -> Void

    var body : some View {
        VStack(spacing: 8) {
            Button(String(localized: "Delete FlyFun account"), role: .destructive) {
                self.failure = nil
                self.isPresentingConfirm = true
            }
            .font(.footnote)
            .accessibilityIdentifier("DeleteFlyFunAccount")
            // an alert, not a confirmation dialog: the text is long, and an alert scrolls
            .alert(String(localized: "Delete your FlyFun account?"), isPresented: $isPresentingConfirm) {
                Button(String(localized: "Delete FlyFun account"), role: .destructive, action: delete)
                Button(String(localized: "Cancel"), role: .cancel) {}
            } message: {
                Text(Self.explanation(airlineIsConnected: self.account.isLinkedToFlyFun))
            }
            if deleting {
                ProgressView()
            }
            if let failure {
                Text(failure)
                    .font(.footnote)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
            }
        }
    }

    /// What `DELETE /auth/account` really deletes (checked in flyfun-weather d397c49c,
    /// `_on_delete_user`, and flyfun-forms 8ed97dd, `purge_orphans`). Forms keeps people, documents and flights on the user's devices
    /// and in iCloud, never on its server, so they stay. This device only knows of a connection
    /// made or seen here, hence "unless".
    static func explanation(airlineIsConnected : Bool) -> String {
        let airline = airlineIsConnected
            ? String(localized: "Your airline is connected to it, so it goes too, with its flights, passengers and tickets: it stops working within about an hour, and is deleted within about two days.")
            : String(localized: "An airline connected to it is deleted too. Yours isn't connected, and stays, unless you connected it on another device.")
        return [String(localized: "This deletes the account you use for all FlyFun apps, with your FlyFun Weather data (flights, briefings, aircraft, settings) and your FlyFun Forms data on our server."),
                airline,
                String(localized: "People, documents and flights in the FlyFun Forms app stay on your devices."),
                String(localized: "This can't be undone.")].joined(separator: "\n\n")
    }

    private func delete() {
        let signIn = FlyFunSignIn(flyfun: self.flyfun, remote: self.remote)
        let connected = self.account.isLinkedToFlyFun
        self.deleting = true
        Task { @MainActor in
            defer { self.deleting = false }
            do {
                try await signIn.deleteFlyFunAccount(airlineIsConnected: connected)
                self.onDeleted()
            } catch {
                self.failure = error.localizedDescription
            }
        }
    }
}
