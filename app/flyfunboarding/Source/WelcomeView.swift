//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import SwiftUI

/// Shown once after an update to 4.0 (#25): Boarding is now part of FlyFun. When to show it is
/// decided by `AccountModel.checkWelcome`.
struct WelcomeView : View {
    /// A 3.1 session goes on without FlyFun: nothing to sign in to now, it can be connected later
    let isSignedIn : Bool
    let onContinue : () -> Void

    var body : some View {
        ScrollView {
            VStack(spacing: 20) {
                Image("FlyFunLogo")
                    .imageScale(.large)
                    .foregroundColor(.accentColor)
                Text(String(localized: "Boarding is now part of FlyFun"))
                    .font(.title)
                    .bold()
                    .multilineTextAlignment(.center)
                Text(message)
                    .multilineTextAlignment(.center)
                Button(String(localized: "Continue"), action: onContinue)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("WelcomeContinue")
            }
            .padding()
        }
    }

    private var message : String {
        if isSignedIn {
            return String(localized: "You are still signed in, and your passengers and flights are kept. To use your FlyFun account, the same as for FlyFun Weather and FlyFun Forms, connect your airline to it in Account and Settings (the gear button).")
        }
        return String(localized: "Sign in with your FlyFun account. Your passengers and flights are kept; if we can't find them, you can start fresh.")
    }
}

#Preview("Signed in") {
    WelcomeView(isSignedIn: true) {}
}

#Preview("To sign in") {
    WelcomeView(isSignedIn: false) {}
}
