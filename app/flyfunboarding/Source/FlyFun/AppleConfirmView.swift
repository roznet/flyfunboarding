//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import SwiftUI
import AuthenticationServices
import OSLog

/// A Sign in with Apple just done, to prove that the airline is the user's
struct AppleProof {
    /// The Apple id that signed in, to compare with the airline's before anything is sent
    let user : String
    let identityToken : String
    let nonce : BoardingAppleNonce
}

/// Asks to sign in with Apple once, to connect or disconnect the airline (account screen).
/// It doesn't start a session itself: `confirmed` gets the proof.
struct AppleConfirmView : View {
    @Environment(\.colorScheme) private var colorScheme
    let explanation : String
    let confirmed : (AppleProof) -> Void
    let cancelled : () -> Void
    @State private var nonce = BoardingAppleNonce()
    @State private var failed = false

    var body : some View {
        VStack(spacing: 12) {
            Text(explanation).multilineTextAlignment(.center)
            SignInWithAppleButton(onRequest: { request in
                self.nonce = BoardingAppleNonce()
                self.failed = false
                request.nonce = self.nonce.hashed
            }, onCompletion: { result in
                switch result {
                case .success(let authorization):
                    if let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                       let data = credential.identityToken,
                       let token = String(data: data, encoding: .utf8) {
                        self.confirmed(AppleProof(user: credential.user, identityToken: token, nonce: self.nonce))
                    }else{
                        Logger.app.error("No identity token from Apple")
                        self.failed = true
                    }
                case .failure(let error):
                    Logger.app.error("failed to authorize \(error)")
                    self.failed = (error as? ASAuthorizationError)?.code != .canceled
                }
            })
            .frame(width: 200, height: 40, alignment: .center)
            .signInWithAppleButtonStyle(colorScheme == .dark ? .whiteOutline : .black)
            .id(colorScheme) // the style is only read when the button is made
            if failed {
                Text(String(localized: "Sign in failed, please try again"))
                    .foregroundColor(.red)
            }
            Button(String(localized: "Cancel"), role: .cancel, action: self.cancelled)
                .font(.footnote)
        }
    }
}
