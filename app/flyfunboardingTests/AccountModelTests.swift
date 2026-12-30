//  MIT License
//
//  Created on 29/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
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

import XCTest
@testable import flyfunboarding

final class AccountModelTests: XCTestCase {
    typealias AppSettings = flyfunboarding.Settings

    /// The sign in screen shows or goes as the session changes, with no notification
    @MainActor
    func testStatusFollowsSession() async {
        // uses the simulator's keychain: put back what was there
        let saved = AppSettings.shared.currentAirline
        let savedToken = AppSettings.shared.accessToken
        defer {
            AppSettings.shared.currentAirline = nil
            if let saved = saved, let savedToken = savedToken {
                AppSettings.shared.signedIn(session: Airline.Session(airline: saved, token: savedToken))
            }
        }
        let account = AccountModel()
        let airline = Airline(airlineName: "Test", appleIdentifier: "000000.invented.0000", airlineId: 12, airlineIdentifier: "invented")

        /// the status is set on the main queue: let it run
        func status() async -> AccountModel.Status {
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            return account.status
        }

        account.signedIn(session: Airline.Session(airline: airline, token: "ffb_test"))
        let afterSignIn = await status()
        XCTAssertEqual(afterSignIn, .signedIn)

        account.sessionExpired()
        let afterExpiry = await status()
        XCTAssertEqual(afterExpiry, .notSignedIn)

        account.signedIn(session: Airline.Session(airline: airline, token: "ffb_test2"))
        account.currentAirline = nil
        let afterSignOut = await status()
        XCTAssertEqual(afterSignOut, .notSignedIn)
    }

    // MARK: - The message after an update to 4.0 (#25)

    /// Runs `body` with this airline on the device and the message never read, then puts back
    /// the simulator's keychain
    @MainActor
    private func withDevice(airline identifier : String?, linked : Bool = false, _ body : () throws -> Void) rethrows {
        let saved = (AppSettings.shared.airlineIdentifier, AppSettings.shared.flyfunLinkedAirline, AppSettings.shared.flyfunWelcomeSeen)
        defer {
            AppSettings.shared.airlineIdentifier = saved.0
            AppSettings.shared.flyfunLinkedAirline = saved.1
            AppSettings.shared.flyfunWelcomeSeen = saved.2
        }
        AppSettings.shared.airlineIdentifier = identifier
        AppSettings.shared.flyfunLinkedAirline = linked ? (identifier ?? "") : ""
        AppSettings.shared.flyfunWelcomeSeen = nil
        try body()
    }

    @MainActor
    func testWelcomeIsShownOnceAfterAnUpdate() {
        withDevice(airline: "invented") {
            let account = AccountModel()
            XCTAssertFalse(account.showsWelcome)
            account.checkWelcome()
            XCTAssertTrue(account.showsWelcome)

            // closed without reading it: still there at the next launch
            let relaunched = AccountModel()
            relaunched.checkWelcome()
            XCTAssertTrue(relaunched.showsWelcome)

            relaunched.welcomeRead()
            XCTAssertFalse(relaunched.showsWelcome)
            let later = AccountModel()
            later.checkWelcome()
            XCTAssertFalse(later.showsWelcome)
        }
    }

    /// A new user has an airline from the second launch on: that is not an update
    @MainActor
    func testWelcomeIsNeverShownToANewUser() {
        withDevice(airline: nil) {
            let first = AccountModel()
            first.checkWelcome()
            XCTAssertFalse(first.showsWelcome)

            AppSettings.shared.airlineIdentifier = "invented"
            let second = AccountModel()
            second.checkWelcome()
            XCTAssertFalse(second.showsWelcome)
        }
    }

    @MainActor
    func testWelcomeIsNotShownForAConnectedAirline() {
        withDevice(airline: "invented", linked: true) {
            let account = AccountModel()
            account.checkWelcome()
            XCTAssertFalse(account.showsWelcome)

            // nor after disconnecting it
            AppSettings.shared.flyfunLinkedAirline = ""
            let later = AccountModel()
            later.checkWelcome()
            XCTAssertFalse(later.showsWelcome)
        }
    }

    @MainActor
    func testDataChanges() {
        let changes = DataChanges()
        changes.flightsChanged()
        changes.flightsChanged()
        changes.ticketsChanged()
        XCTAssertEqual(changes.flights, 2)
        XCTAssertEqual(changes.tickets, 1)
        XCTAssertEqual(changes.aircraft, 0)
    }
}
