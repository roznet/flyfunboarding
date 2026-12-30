//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import Foundation
import OSLog

enum FlyFunSignInError : LocalizedError, Equatable {
    /// No FlyFun account on this device, or weather doesn't accept it any more
    case notSignedInToFlyFun
    /// FlyFun sign-in isn't turned on yet, on weather or on the boarding server
    case notAvailable
    /// The FlyFun account is suspended or not approved
    case flyFunAccountRefused
    case unreachable
    /// The airline is linked to another FlyFun account, or this FlyFun account to another
    /// airline that has data (409)
    case linkedElsewhere
    /// The boarding server refused the ticket (expired, used, or weather and the server
    /// disagree): nothing changed, try again
    case ticketRefused
    /// The airline refused the token this device kept for it
    case oldTokenRefused
    /// The server wants the airline's owner to sign in with Apple again before connecting it
    case needsApple
    /// Signed in with another Apple id than the airline's
    case otherAppleID
    /// FlyFun refused the sign-in itself: a wrong or old code, an Apple token it doesn't take
    case signInRefused
    /// FlyFun answered, and didn't delete the account: the session ended, or the server failed
    case deletionRefused
    /// No answer to the deletion: the request may or may not have arrived
    case deletionUnconfirmed

    /// flyfun-common's sign-in throws bare `URLError`s, whose messages mean nothing here
    static func forUser(_ error : Error) -> Error {
        guard let urlError = error as? URLError else { return error }
        return urlError.code == .userAuthenticationRequired ? FlyFunSignInError.signInRefused : FlyFunSignInError.unreachable
    }

    var errorDescription: String? {
        switch self {
        case .notSignedInToFlyFun:
            return String(localized: "Sign in to FlyFun first.")
        case .notAvailable:
            return String(localized: "Signing in with FlyFun isn't available yet. Use Sign in with Apple for now.")
        case .flyFunAccountRefused:
            return String(localized: "Your FlyFun account can't be used at the moment.")
        case .unreachable:
            return String(localized: "Couldn't reach the server. Check your connection and try again.")
        case .linkedElsewhere:
            return String(localized: "This airline is already connected to another FlyFun account, or this FlyFun account already has another airline with data.")
        case .ticketRefused:
            return String(localized: "FlyFun sign-in was refused. Nothing changed, please try again.")
        case .oldTokenRefused:
            return String(localized: "Your session has ended. Please sign in again.")
        case .needsApple:
            return String(localized: "Sign in with Apple again to confirm that this airline is yours.")
        case .otherAppleID:
            return String(localized: "This airline belongs to another Apple ID. Nothing changed.")
        case .signInRefused:
            return String(localized: "FlyFun didn't accept the sign-in. If you used a code, check it or ask for a new one.")
        case .deletionRefused:
            return String(localized: "FlyFun didn't delete your account, and you are still signed in. Your session may have ended: sign out, sign in again, then try once more.")
        case .deletionUnconfirmed:
            return String(localized: "No answer from FlyFun: your account may or may not be deleted. Check your connection and try again. If FlyFun then refuses, it was probably deleted: sign out.")
        }
    }
}

/// What this device knew about the airline before signing in, read from `Settings` before
/// anything is written. Used to find the airline of a 3.x install again (issue #24).
struct DeviceAirline : Equatable {
    /// The airline last used on this device
    let airlineIdentifier : String?
    /// Its access token, from 3.1 on (`ffb_`). nil for 3.0, or after the server refused it
    let token : String?

    static var current : DeviceAirline {
        return DeviceAirline(airlineIdentifier: Settings.shared.airlineIdentifier,
                             token: Settings.shared.accessToken)
    }
}

/// The steps between a FlyFun account and the airline's own session on the boarding server.
/// The FlyFun token stays in `FlyFunAccount`; the boarding server only ever gets tickets.
@MainActor
struct FlyFunSignIn {
    let flyfun : FlyFunAccount
    let remote : RemoteService

    enum Outcome {
        /// The airline's session is started
        case signedIn(Airline)
        /// The device still holds the token of another airline. Asked, never linked silently:
        /// the token proves the airline, not that it belongs to whoever signed in to FlyFun
        /// (a phone handed over). Then `connectOldAirline` or `startFresh`.
        case oldAirlineToConnect(found: Airline.Session)
        /// FlyFun found or made an airline that isn't the one this device used, and the old
        /// one can't be linked with what the device holds (3.0: no token; 3.1: a token that
        /// isn't from the last minutes). The screen offers Sign in with Apple, then
        /// `linkCurrentAirline`, and "Start fresh" (`startFresh`).
        case oldAirlineNeedsApple(found: Airline.Session)
        /// The old airline is linked to another FlyFun account: start fresh, or keep using
        /// the old airline with its Apple session
        case oldAirlineLinkedElsewhere(found: Airline.Session)
    }

    /// Sign in to the boarding server with the FlyFun account (the sign in screen).
    ///
    /// The server gives the airline linked to the FlyFun user, or for an Apple account the
    /// Apple airline, or a new one. When that isn't the airline this device used, nothing is
    /// started and the old token is kept: the user chooses what happens with the old airline.
    func signIn(device : DeviceAirline = .current, airlineName : String? = nil) async throws -> Outcome {
        let found = try await self.remote.flyfunSession(ticket: try await self.flyfun.boardingTicket(),
                                                       airlineName: airlineName)
        guard let old = device.airlineIdentifier,
              old != found.airline.airlineIdentifier
        else {
            self.remote.adopt(session: found)
            return .signedIn(found.airline)
        }
        guard device.token != nil else {
            Logger.app.info("Airline on this device not found by FlyFun, and no token to link it")
            return .oldAirlineNeedsApple(found: found)
        }
        return .oldAirlineToConnect(found: found)
    }

    /// After `oldAirlineToConnect`, when the user says the airline is theirs: links it to the
    /// FlyFun user and keeps it. The server then deletes the new, empty one. The old token is
    /// never dropped before the link worked (it is the device's only way back to its data).
    func connectOldAirline(device : DeviceAirline = .current, found : Airline.Session) async throws -> Outcome {
        guard let old = device.airlineIdentifier, let oldToken = device.token
        else { return .oldAirlineNeedsApple(found: found) }
        do {
            let airline = try await self.remote.link(airlineIdentifier: old, token: oldToken,
                                                     ticket: try await self.flyfun.boardingTicket())
            // the old token keeps working once linked: it is the session
            self.remote.adopt(session: Airline.Session(airline: airline, token: oldToken))
            return .signedIn(airline)
        } catch FlyFunSignInError.linkedElsewhere {
            return .oldAirlineLinkedElsewhere(found: found)
        } catch FlyFunSignInError.needsApple {
            return .oldAirlineNeedsApple(found: found)
        } catch FlyFunSignInError.oldTokenRefused {
            // the old token is gone (revoked, expired; checked with the airline itself, not
            // assumed from the link's 401): only Apple can still prove the airline is ours
            return .oldAirlineNeedsApple(found: found)
        }
    }

    /// After `oldAirlineNeedsApple`: the user signed in with Apple (today's `airline/create`,
    /// which started the old airline's session). Links it to the FlyFun user.
    @discardableResult
    func linkCurrentAirline() async throws -> Airline {
        guard let identifier = self.remote.store.airlineIdentifier,
              let bearer = self.remote.store.authorizationBearer
        else { throw RemoteError.notSignedIn }
        guard bearer.hasPrefix("Bearer ") else { throw RemoteError.notSignedIn }
        let token = String(bearer.dropFirst("Bearer ".count))
        let airline = try await self.remote.link(airlineIdentifier: identifier, token: token,
                                                 ticket: try await self.flyfun.boardingTicket())
        self.remote.store.currentAirline = airline
        return airline
    }

    /// The account screen, after `needsApple`: a new session with Apple, then the link
    func linkCurrentAirline(with proof : AppleProof) async throws {
        try self.checkOwner(proof)
        try await self.remote.signIn(identityToken: proof.identityToken, nonce: proof.nonce, airlineName: nil)
        try await self.linkCurrentAirline()
    }

    /// The account screen: the airline leaves the FlyFun account
    func unlinkCurrentAirline(with proof : AppleProof) async throws {
        try self.checkOwner(proof)
        try await self.remote.unlink(identityToken: proof.identityToken, nonce: proof.nonce)
    }

    /// Another Apple id would start the session of another airline, or make a new one
    private func checkOwner(_ proof : AppleProof) throws {
        guard proof.user == self.remote.store.currentAirline?.appleIdentifier
        else { throw FlyFunSignInError.otherAppleID }
    }

    /// Deletes the FlyFun account, then signs out of it, and of the airline if it is connected:
    /// the boarding server stops it within about an hour, and deletes it once FlyFun has said
    /// "deleted" twice, 20 h apart. An airline that isn't connected goes on.
    func deleteFlyFunAccount(airlineIsConnected : Bool) async throws {
        try await self.flyfun.deleteAccount()
        if airlineIsConnected {
            await self.remote.signOut()
        }
    }

    /// Use the airline FlyFun found or made, and leave the old one
    func startFresh(with found : Airline.Session) {
        self.remote.adopt(session: found)
    }
}
