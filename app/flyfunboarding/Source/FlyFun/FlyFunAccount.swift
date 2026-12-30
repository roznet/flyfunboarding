//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import Foundation
import AuthenticationServices
import FlyFunCommon
import RZUtilsSwift
import Observation
import OSLog

/// The FlyFun account signed in on this device (issue #24): a session on the **weather**
/// server, the one FlyFun Weather and FlyFun Forms use, kept in this device's keychain only.
///
/// What it is for, and nothing else:
/// - signing in to FlyFun (Apple, Google, email code),
/// - asking weather for a 60-second ticket that the boarding server redeems
///   (flyfun-common `designs/app-ticket.md`),
/// - later, importing a flight from weather.
///
/// **This session never talks to the boarding server.** `RollingBearerSession` puts the FlyFun
/// token on every request it sends, whatever the host, so only weather's URLs go through it.
/// `RemoteService` has its own `URLSession` and never sees the token.
@Observable @MainActor
final class FlyFunAccount {
    /// flyfun-common's allowlist of callback schemes has it from 0.6.22
    static let callbackScheme = "flyfunboarding"
    /// The audience of the tickets for the boarding server
    static let ticketAudience = "boarding"

    @ObservationIgnored let weatherUrl : URL
    @ObservationIgnored let tokenStore : any BearerTokenStore
    @ObservationIgnored private(set) var session : RollingBearerSession!
    @ObservationIgnored let auth : FlyFunAuthService

    /// Mirrors the keychain, for the screens. Calls use `session`, which reads the store.
    private(set) var isSignedIn : Bool

    init(weatherUrl : URL = Secrets.shared.flyfunWeatherUrl,
         tokenStore : (any BearerTokenStore)? = nil,
         urlSession : URLSession = URLSession(configuration: .default)) {
        self.weatherUrl = weatherUrl
        // kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly: not in backups, not synced
        let store = tokenStore ?? KeychainBearerTokenStore(service: "net.ro-z.flyfunboarding.flyfun")
        self.tokenStore = store
        self.isSignedIn = store.token != nil
        self.auth = FlyFunAuthService(config: .init(baseURL: weatherUrl, callbackScheme: Self.callbackScheme))
        self.session = RollingBearerSession(store: store, session: urlSession, onUnauthorized: { [weak self] in
            // weather refused the token and the session cleared it: FlyFun only is signed out,
            // the airline's own session goes on until the boarding server refuses it
            await self?.refresh()
        })
    }

    private func refresh() {
        self.isSignedIn = self.tokenStore.token != nil
    }

    // MARK: - Sign in

    /// Google, through weather's web sign-in, back to the app with `flyfunboarding://`
    func signInWithGoogle() async throws {
        self.adopt(token: try await self.auth.signIn(provider: "google"))
    }

    /// Sign in with Apple in the app. `nonce` is the one whose hash went in the request.
    func signIn(apple credential : ASAuthorizationAppleIDCredential, nonce : AppleSignInNonce) async throws {
        self.adopt(token: try await self.auth.exchangeAppleCredential(credential, nonce: nonce))
    }

    func requestEmailCode(email : String) async throws {
        try await self.auth.requestMagicLinkCode(email: email)
    }

    func signIn(email : String, code : String) async throws {
        self.adopt(token: try await self.auth.consumeMagicLinkCode(email: email, code: code))
    }

    func signOut() {
        self.tokenStore.token = nil
        self.refresh()
    }

    private func adopt(token : String) {
        Logger.app.info("Signed in to FlyFun")
        self.tokenStore.token = token
        self.refresh()
    }

    // MARK: - Tickets

    /// A ticket for the boarding server. Never stored, never logged: it goes at once in the
    /// body of `airline/flyfun` or `airline/{id}/link`, and nowhere else.
    func boardingTicket() async throws -> String {
        guard self.isSignedIn else { throw FlyFunSignInError.notSignedInToFlyFun }
        do {
            return try await self.auth.appTicket(for: Self.ticketAudience, session: self.session).ticket
        } catch FlyFunAPIError.unauthorized {
            throw FlyFunSignInError.notSignedInToFlyFun
        } catch FlyFunAPIError.notFound {
            // weather doesn't issue tickets for boarding (APP_TICKET_AUDIENCES)
            throw FlyFunSignInError.notAvailable
        } catch FlyFunAPIError.forbidden {
            throw FlyFunSignInError.flyFunAccountRefused
        } catch let error as FlyFunAPIError {
            // no network, or weather failing (5xx, too many tries)
            Logger.app.error("No ticket from FlyFun: \(error)")
            throw FlyFunSignInError.unreachable
        }
    }
}
