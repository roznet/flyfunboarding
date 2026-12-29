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

struct InitialSigninView: View {
    @Environment(\.colorScheme) var colorScheme
    
    @EnvironmentObject var accountStatus : AccountModel
    
    @State private var airlineName : String = Settings.shared.airlineName
    @State private var nonce = AppleSignInNonce()
    @State private var signInFailed : Bool = false
    // Already has an airline on this device: updated from a version without access token, or session expired
    private let isReturning : Bool = Settings.shared.airlineIdentifier != nil
    @State private var isTextFieldEmpty : Bool =  Settings.shared.airlineName.isEmpty
    
    var body: some View {
        VStack {
            VStack {
                Image("FlyFunLogo")
                    .imageScale(.large)
                    .foregroundColor(.accentColor)
                Text(NSLocalizedString("Welcome to FlyFun Boarding", comment: ""))
                    .font(.title)
                    .bold()
                    .multilineTextAlignment(.center)
                    .padding()
                if isReturning {
                    Text(NSLocalizedString("Please sign in again to continue with your Airline. Your passengers, flights and tickets are still there.", comment: "")).multilineTextAlignment(.center)
                }else{
                    Text(NSLocalizedString("To create your Airline, and start issuing boarding pass, give it a name and Sign In With Apple", comment: "")).multilineTextAlignment(.center)
                }
            }
            Spacer()
            VStack{
                HStack{
                    Text( NSLocalizedString("Airline Name", comment: ""))
                    TextField(NSLocalizedString("My Airline", comment: ""), text: $airlineName)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: airlineName) {
                            _,value in
                            isTextFieldEmpty = value.isEmpty
                        }
                }
            }
            Spacer()
            VStack {
                if isTextFieldEmpty {
                    Text(NSLocalizedString("Enter a name to enable sign in", comment: ""))
                        .foregroundColor(.secondary)
                }else{
                    if colorScheme.self == .dark {
                        signInButton(.whiteOutline)
                            .disabled(isTextFieldEmpty)
                    } else {
                        signInButton(.black)
                            .disabled(isTextFieldEmpty)
                    }
                }
                if signInFailed {
                    Text(NSLocalizedString("Sign in failed, please try again", comment: ""))
                        .foregroundColor(.red)
                }
            }
            Spacer()
            
        }
        .padding()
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
            Settings.shared.userFullName = fullName
        }
        self.signInFailed = false
        let name = Airline.nameToSend(typed: self.airlineName, suggested: Settings.shared.airlineName)
        let nonce = self.nonce
        Task { @MainActor in
            do {
                // success: Settings notifies AccountModel, which shows the airline
                try await RemoteService.shared.signIn(identityToken: identityToken, nonce: nonce, airlineName: name)
                self.signInFailed = false
            }catch{
                // the screen says sign in failed; the reason goes in the alert
                self.signInFailed = true
                ErrorReporter.shared.report(error)
            }
        }
    }
    
    func signInButton(_ style: SignInWithAppleButton.Style) -> some View {
        SignInWithAppleButton(
            onRequest: { request in
                self.nonce = AppleSignInNonce()
                request.requestedScopes = [.fullName]
                request.nonce = self.nonce.hashed
            },
            onCompletion: { result in
                switch result {
                case .success(let authorization):
                    // Handle autorization
                    self.register(authorization: authorization)
                    break
                case .failure(let error):
                    // Handle error
                    Logger.app.error("failed to authorize \(error)")
                    if (error as? ASAuthorizationError)?.code != .canceled {
                        self.signInFailed = true
                    }
                    break
                }
            }
        )
        .frame(width: 200, height: 40, alignment: .center)
        .signInWithAppleButtonStyle(style)
    }
    
    
}

struct InitialSigninView_Previews: PreviewProvider {
    static var previews: some View {
        InitialSigninView()
    }
}
