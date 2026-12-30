//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import SwiftUI
import AuthenticationServices
import FlyFunCommon
import OSLog

/// The ways to sign in to FlyFun (issue #24): Apple, Google, an email code. Shown by the sign
/// in screen and by the account screen. Calls `onSignedIn` once `FlyFunAccount` holds a
/// FlyFun session; what happens with the airline is the caller's.
struct FlyFunSignInView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(FlyFunAccount.self) private var flyfun
    @Environment(ErrorReporter.self) private var errors

    let onSignedIn : @MainActor () async -> Void

    @State private var nonce : AppleSignInNonce? = nil
    @State private var email : String = ""
    @State private var code : String = ""
    @State private var codeSent : Bool = false
    @State private var working : Bool = false

    var body: some View {
        VStack(spacing: 12) {
            Text(String(localized: "Use the same sign-in as FlyFun Weather."))
                .bold()
                .multilineTextAlignment(.center)
            Text(String(localized: "Signing in another way, for example Google instead of Apple, usually means another, empty account."))
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            SignInWithAppleButton(.signIn, onRequest: { request in
                let nonce = try? AppleSignInNonce.generate()
                self.nonce = nonce
                request.requestedScopes = [.fullName, .email]
                request.nonce = nonce?.hashed
            }, onCompletion: { result in
                switch result {
                case .success(let authorization):
                    guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                          let nonce = self.nonce
                    else {
                        Logger.app.error("No credential or nonce for FlyFun's Sign in with Apple")
                        self.errors.report(FlyFunSignInError.signInRefused)
                        return
                    }
                    self.run { try await self.flyfun.signIn(apple: credential, nonce: nonce) }
                case .failure(let error):
                    if (error as? ASAuthorizationError)?.code != .canceled {
                        Logger.app.error("Sign in with Apple for FlyFun failed \(error)")
                        self.errors.report(error)
                    }
                }
            })
            .signInWithAppleButtonStyle(colorScheme == .dark ? .whiteOutline : .black)
            .frame(maxWidth: 280, minHeight: 44, maxHeight: 44)
            .accessibilityIdentifier("FlyFunAppleSignIn")

            Button {
                self.run { try await self.flyfun.signInWithGoogle() }
            } label: {
                Text(String(localized: "Continue with Google")).frame(maxWidth: 280, minHeight: 32)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("FlyFunGoogleSignIn")

            VStack(spacing: 8) {
                TextField(String(localized: "Email"), text: $email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                if codeSent {
                    TextField(String(localized: "Code from the email"), text: $code)
                        .textContentType(.oneTimeCode)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                    Button(String(localized: "Sign in with the code")) {
                        let email = self.email, code = self.code
                        self.run { try await self.flyfun.signIn(email: email, code: code) }
                    }
                    .disabled(code.count < 6)
                }else{
                    Button(String(localized: "Email me a code")) {
                        let email = self.email
                        self.run(signsIn: false) {
                            try await self.flyfun.requestEmailCode(email: email)
                            self.codeSent = true
                        }
                    }
                    .disabled(!email.contains("@"))
                }
            }
            .frame(maxWidth: 280)

            if working {
                ProgressView()
            }
        }
        .disabled(working)
    }

    private func run(signsIn : Bool = true, _ operation : @escaping @MainActor () async throws -> Void) {
        self.working = true
        Task { @MainActor in
            defer { self.working = false }
            do {
                try await operation()
                if signsIn && self.flyfun.isSignedIn {
                    await self.onSignedIn()
                }
            } catch {
                // a closed Google sheet is a choice, not an error
                if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    || (error as? URLError)?.code == .cancelled { return }
                self.errors.report(FlyFunSignInError.forUser(error))
            }
        }
    }
}
