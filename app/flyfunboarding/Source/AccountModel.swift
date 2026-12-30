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


import Foundation
import AuthenticationServices
import CryptoKit
import OSLog
import Observation

/// One-time value that ties an Apple identity token to this sign-in: Apple gets the hash
/// (and signs it in the token), our server gets the raw value and compares.
/// Not FlyFunCommon's `AppleSignInNonce`: this one is for the boarding server's own
/// `airline/create` (hex raw value, as since 3.1).
struct BoardingAppleNonce {
    let raw : String
    
    /// What to set as `ASAuthorizationAppleIDRequest.nonce`
    var hashed : String { return SHA256.hash(data: Data(self.raw.utf8)).map { String(format: "%02x", $0) }.joined() }
    
    init() {
        // SystemRandomNumberGenerator is cryptographically secure on Apple platforms
        var generator = SystemRandomNumberGenerator()
        self.raw = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
    }
    
    init(raw : String) {
        self.raw = raw
    }
}

/// Whether an airline is signed in, for `MainView`, and the session store of the app's
/// `RemoteService`: every sign in, sign out and expired session goes through it, so the
/// status follows without notifications. The values themselves are kept in `Settings`.
@Observable
final class AccountModel : RemoteSessionStore {
   
    enum Status {
        case unknown
        case signedIn
        case notSignedIn
    }
    /// Only changed on the main thread
    var status : Status = .unknown
    
    /// Asks Apple whether the user's Apple ID is still valid for the app
    func validateCredential() {
        let appleProvider = ASAuthorizationAppleIDProvider()
        if let user = Settings.shared.userIdentifier, user.isEmpty {
            // an airline made by FlyFun sign-in has no Apple id: its token is the only check,
            // and the server says when it ends
            self.status = Settings.shared.currentAirline != nil ? .signedIn : .notSignedIn
        }else if let user = Settings.shared.userIdentifier {
            appleProvider.getCredentialState(forUserID: user) {
                credentialState, error in
                var newStatus : Status = .notSignedIn
                switch credentialState {
                case .authorized:
                    Logger.app.info("User logged in")
                    newStatus = .signedIn
                    if Settings.shared.currentAirline == nil {
                        Logger.app.info("Known Apple user but no access token or airline, need to sign in")
                        newStatus = .notSignedIn
                    }
                        
                case .revoked, .notFound, .transferred:
                    Logger.app.info("User not logged in")
                default:
                    break
                }
                DispatchQueue.main.async {
                    // a sign in or an expired session while Apple answered is newer
                    if self.status == .unknown {
                        self.status = newStatus
                    }
                }
            }
        }else{
            self.status = .notSignedIn
        }
    }
    
    /// After a change of session: signed in if there is an airline with a token
    private func sessionChanged() {
        let newStatus : Status = (Settings.shared.currentAirline != nil) ? .signedIn : .notSignedIn
        DispatchQueue.main.async {
            self.status = newStatus
            self.isLinkedToFlyFun = AccountModel.linkedNow()
        }
    }
    
    // MARK: - For the sign in screen
    
    /// The name last used on this device, suggested for the airline
    var airlineName : String { Settings.shared.airlineName }
    /// Already has an airline on this device: updated from a version without access token, or session expired
    var isReturning : Bool { Settings.shared.airlineIdentifier != nil }
    /// The signed in airline is known to be linked to a FlyFun account. Observable: changed
    /// by `linkedToFlyFun`
    private(set) var isLinkedToFlyFun : Bool = AccountModel.linkedNow()

    private static func linkedNow() -> Bool {
        guard let identifier = Settings.shared.airlineIdentifier else { return false }
        return Settings.shared.flyfunLinkedAirline == identifier
    }
    /// Apple gives the name only at the first sign in
    func remember(fullName : PersonNameComponents) {
        Settings.shared.userFullName = fullName
    }
    
    // MARK: - The message about FlyFun after an update to 4.0 (#25)
    
    /// `MainView` shows `WelcomeView` until it is read
    private(set) var showsWelcome : Bool = false
    
    /// At launch, before anyone can sign in: an airline on this device means an update. Anyone
    /// else is new, and must not be taken for an update at the next launch. An airline already
    /// connected to FlyFun has nothing to learn from the message.
    func checkWelcome() {
        guard Settings.shared.flyfunWelcomeSeen != true else { return }
        if self.isReturning && !self.isLinkedToFlyFun {
            self.showsWelcome = true
        }else{
            Settings.shared.flyfunWelcomeSeen = true
        }
    }
    
    func welcomeRead() {
        Settings.shared.flyfunWelcomeSeen = true
        self.showsWelcome = false
    }
    
    // MARK: - RemoteSessionStore
    
    var currentAirline: Airline? {
        get { Settings.shared.currentAirline }
        set {
            Settings.shared.currentAirline = newValue
            self.sessionChanged()
        }
    }
    var airlineIdentifier: String? { Settings.shared.airlineIdentifier }
    var authorizationBearer: String? { Settings.shared.authorizationBearer }
    var airlinePublicKey: String {
        get { Settings.shared.airlinePublicKey }
        set { Settings.shared.airlinePublicKey = newValue }
    }
    func signedIn(session: Airline.Session) {
        Settings.shared.signedIn(session: session)
        self.sessionChanged()
    }
    func sessionExpired() {
        Settings.shared.sessionExpired()
        self.sessionChanged()
    }
    func unlinkedFromFlyFun() {
        Settings.shared.flyfunLinkedAirline = ""
        DispatchQueue.main.async {
            self.isLinkedToFlyFun = false
        }
    }
    func linkedToFlyFun(airlineIdentifier: String) {
        Settings.shared.flyfunLinkedAirline = airlineIdentifier
        DispatchQueue.main.async {
            self.isLinkedToFlyFun = AccountModel.linkedNow()
        }
    }
}
