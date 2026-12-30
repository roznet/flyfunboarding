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
import AuthenticationServices
import OSLog

/// The sign in screen (issue #24): FlyFun first, then the airline's session on the boarding
/// server (`FlyFunSignIn`). Sign in with Apple alone, as before 4.0, stays for two cases:
/// finding the airline of a 3.0 install, and a server where FlyFun sign-in isn't on yet.
struct InitialSigninView: View {
    @Environment(\.colorScheme) var colorScheme

    @Environment(AccountModel.self) private var account
    @Environment(FlyFunAccount.self) private var flyfun
    @Environment(ErrorReporter.self) private var errors
    @Environment(\.remoteService) private var remote
    @State private var airlineName : String = ""
    @State private var nonce = BoardingAppleNonce()
    @State private var signInFailed : Bool = false

    enum Step : Equatable {
        /// Sign in to FlyFun, or wait for the airline once signed in
        case flyfun
        /// This device still has another airline: connect it to the FlyFun account?
        case oldAirlineToConnect
        /// FlyFun found another airline than this device's, and only Apple can find it
        case oldAirlineNeedsApple
        /// The airline of this device is linked to another FlyFun account
        case oldAirlineLinkedElsewhere
        /// FlyFun sign-in isn't on, on weather or here: Sign in with Apple as before
        case appleOnly
    }
    @State private var step : Step = .flyfun
    @State private var found : Airline.Session? = nil
    @State private var working : Bool = false
    /// Signs in with the FlyFun account already on the device at most once per screen, so a
    /// refused session doesn't loop
    @State private var triedSavedAccount : Bool = false

    private var isReturning : Bool { self.account.isReturning }
    private var signIn : FlyFunSignIn { FlyFunSignIn(flyfun: self.flyfun, remote: self.remote) }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image("FlyFunLogo")
                    .imageScale(.large)
                    .foregroundColor(.accentColor)
                Text(String(localized: "Welcome to FlyFun Boarding"))
                    .font(.title)
                    .bold()
                    .multilineTextAlignment(.center)
                switch step {
                case .flyfun:
                    flyfunStep
                case .oldAirlineToConnect:
                    connectStep
                case .oldAirlineNeedsApple:
                    oldAirlineStep(String(localized: "We couldn't find the flights of this phone in your FlyFun account. Sign in with Apple to find your old flights, or start fresh with an empty airline."))
                case .oldAirlineLinkedElsewhere:
                    oldAirlineStep(String(localized: "The airline of this phone is connected to another FlyFun account, or this FlyFun account already has another airline with data. Sign in with Apple to keep using this phone's airline, or start fresh with the airline of this FlyFun account."))
                case .appleOnly:
                    appleOnlyStep
                }
                if working {
                    ProgressView()
                }
            }
            .padding()
        }
        .disabled(working)
        .onAppear {
            self.airlineName = self.account.airlineName
        }
        .task {
            // a FlyFun account is already on this device: the airline's session ended (90 days,
            // signed out everywhere), get a new one without asking. Only for an airline this
            // device had: signing in can make a new airline, which takes a tap
            if self.isReturning && self.flyfun.isSignedIn && !self.triedSavedAccount && self.step == .flyfun {
                self.triedSavedAccount = true
                await self.signInToAirline(automatic: true)
            }
        }
    }

    // MARK: - Steps

    @ViewBuilder
    private var flyfunStep : some View {
        if isReturning {
            Text(String(localized: "Please sign in again to continue with your Airline. Your passengers, flights and tickets are still there.")).multilineTextAlignment(.center)
        }else{
            Text(String(localized: "Give your Airline a name, and sign in with your FlyFun account.")).multilineTextAlignment(.center)
            airlineNameField
        }
        if flyfun.isSignedIn {
            Button(String(localized: "Continue")) {
                Task { await self.signInToAirline() }
            }
            .buttonStyle(.borderedProminent)
            Button(String(localized: "Use another FlyFun account")) {
                self.flyfun.signOut()
            }
            .font(.footnote)
        }else{
            FlyFunSignInView {
                await self.signInToAirline()
            }
        }
        // FlyFun may not take this app yet (weather's settings), or not this user
        Button(String(localized: "Sign in with Apple instead")) {
            self.step = .appleOnly
        }
        .font(.footnote)
    }

    private var connectStep : some View {
        VStack(spacing: 16) {
            Text(String(localized: "This phone has the airline \(self.account.airlineName), which isn't connected to your FlyFun account. If it is yours, connect it to keep its flights and passengers. Or start fresh with the airline of your FlyFun account."))
                .multilineTextAlignment(.center)
            Button(String(localized: "Connect")) {
                guard let found = self.found else { return }
                Task {
                    await self.follow { try await self.signIn.connectOldAirline(found: found) }
                }
            }
            .buttonStyle(.borderedProminent)
            Button(String(localized: "Start fresh")) {
                if let found = self.found {
                    self.signIn.startFresh(with: found)
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private func oldAirlineStep(_ explanation : String) -> some View {
        VStack(spacing: 16) {
            Text(explanation).multilineTextAlignment(.center)
            appleButton
            Button(String(localized: "Start fresh")) {
                if let found = self.found {
                    self.signIn.startFresh(with: found)
                }
            }
            .buttonStyle(.bordered)
            if signInFailed {
                Text(String(localized: "Sign in failed, please try again"))
                    .foregroundColor(.red)
            }
        }
    }

    private var appleOnlyStep : some View {
        VStack(spacing: 16) {
            Text(String(localized: "To create your Airline, and start issuing boarding pass, give it a name and Sign In With Apple")).multilineTextAlignment(.center)
            airlineNameField
            if airlineName.isEmpty {
                Text(String(localized: "Enter a name to enable sign in"))
                    .foregroundColor(.secondary)
            }else{
                appleButton
            }
            if signInFailed {
                Text(String(localized: "Sign in failed, please try again"))
                    .foregroundColor(.red)
            }
            Button(String(localized: "Sign in with FlyFun instead")) {
                self.step = .flyfun
            }
            .font(.footnote)
        }
    }

    private var airlineNameField : some View {
        HStack{
            Text( String(localized: "Airline Name"))
            TextField(String(localized: "My Airline"), text: $airlineName)
                .textFieldStyle(.roundedBorder)
        }
    }

    // MARK: - FlyFun

    /// `automatic`: nobody tapped, so a FlyFun account that has ended just shows the sign-in
    private func signInToAirline(automatic : Bool = false) async {
        let name = Airline.nameToSend(typed: self.airlineName, suggested: self.account.airlineName)
        await self.follow {
            do {
                return try await self.signIn.signIn(airlineName: name)
            } catch FlyFunSignInError.notSignedInToFlyFun where automatic {
                return nil
            }
        }
    }

    /// Shows the step that goes with the outcome
    private func follow(_ operation : () async throws -> FlyFunSignIn.Outcome?) async {
        self.working = true
        defer { self.working = false }
        do {
            switch try await operation() {
            case nil:
                break // back to the FlyFun sign-in
            case .signedIn:
                break // AccountModel shows the airline
            case .oldAirlineToConnect(let found):
                self.found = found
                self.step = .oldAirlineToConnect
            case .oldAirlineNeedsApple(let found):
                self.found = found
                self.step = .oldAirlineNeedsApple
            case .oldAirlineLinkedElsewhere(let found):
                self.found = found
                self.step = .oldAirlineLinkedElsewhere
            }
        } catch FlyFunSignInError.notAvailable {
            Logger.app.info("FlyFun sign-in not available, Sign in with Apple only")
            self.step = .appleOnly
        } catch {
            self.errors.report(error)
        }
    }

    // MARK: - Sign in with Apple, as before 4.0

    private var appleButton : some View {
        Group {
            if colorScheme == .dark {
                signInButton(.whiteOutline)
            } else {
                signInButton(.black)
            }
        }
    }

    func register(authorization : ASAuthorization) {
        guard let appleCredential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = appleCredential.identityToken,
              let identityToken = String(data: tokenData, encoding: .utf8)
        else {
            Logger.app.error("No identity token from Apple")
            self.signInFailed = true
            return
        }

        // Apple only gives the name the first time
        if let fullName = appleCredential.fullName, fullName.givenName != nil || fullName.familyName != nil {
            self.account.remember(fullName: fullName)
        }
        self.signInFailed = false
        let name = self.step == .appleOnly ? Airline.nameToSend(typed: self.airlineName, suggested: self.account.airlineName) : nil
        let nonce = self.nonce
        let linkAfter = self.step == .oldAirlineNeedsApple
        Task { @MainActor in
            self.working = true
            defer { self.working = false }
            do {
                // success: the session goes to AccountModel, which shows the airline
                try await self.remote.signIn(identityToken: identityToken, nonce: nonce, airlineName: name)
                self.signInFailed = false
                if linkAfter {
                    // best effort: the account screen offers it again if it fails
                    do {
                        try await self.signIn.linkCurrentAirline()
                    } catch {
                        self.errors.report(error)
                    }
                }
            }catch{
                // the screen says sign in failed; the reason goes in the alert
                self.signInFailed = true
                self.errors.report(error)
            }
        }
    }

    func signInButton(_ style: SignInWithAppleButton.Style) -> some View {
        SignInWithAppleButton(
            onRequest: { request in
                self.nonce = BoardingAppleNonce()
                request.requestedScopes = [.fullName]
                request.nonce = self.nonce.hashed
            },
            onCompletion: { result in
                switch result {
                case .success(let authorization):
                    self.register(authorization: authorization)
                case .failure(let error):
                    Logger.app.error("failed to authorize \(error)")
                    if (error as? ASAuthorizationError)?.code != .canceled {
                        self.signInFailed = true
                    }
                }
            }
        )
        .frame(width: 200, height: 40, alignment: .center)
        .signInWithAppleButtonStyle(style)
    }
}

struct InitialSigninView_Previews: PreviewProvider {
    static var previews: some View {
        InitialSigninView().previewEnvironment()
    }
}
