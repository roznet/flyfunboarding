//  MIT License
//
//  Created on 30/12/2026 for flyfunboarding
//
//  Copyright (c) 2026 Brice Rosenzweig
//

import XCTest
import FlyFunCommon
@testable import flyfunboarding

/// "Delete FlyFun account" (#25), on `FakeServer` only: `weather.test` doesn't exist, and
/// nothing here can reach a real account.
@MainActor
final class FlyFunAccountDeletionTests : XCTestCase {
    static let flyfunToken = "flyfun-jwt-test"
    static let deletion = "DELETE /auth/account"

    var store = MemoryStore()
    var remote : RemoteService!
    var flyfun : FlyFunAccount!
    var signIn : FlyFunSignIn { FlyFunSignIn(flyfun: flyfun, remote: remote) }

    override func setUp() async throws {
        FakeServer.reset()
        // flyfun-common sends the deletion with URLSession.shared
        URLProtocol.registerClass(FakeServer.self)
        store = MemoryStore()
        remote = RemoteService(baseUrl: FakeServer.base, store: store, session: FakeServer.session)
        flyfun = FlyFunAccount(weatherUrl: URL(string: "https://weather.test/")!,
                               tokenStore: InMemoryBearerTokenStore(initialToken: Self.flyfunToken),
                               urlSession: FakeServer.session)
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(FakeServer.self)
        for (request, _) in FakeServer.requests where request.url?.host != "weather.test" {
            XCTAssertEqual(request.url?.host, "boarding.test")
            XCTAssertNotEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(Self.flyfunToken)",
                              "the FlyFun token never goes to the boarding server")
        }
    }

    func requests(to host : String) -> [URLRequest] {
        return FakeServer.requests.map { $0.request }.filter { $0.url?.host == host }
    }

    func testDeletesTheAccountAndSignsOutOfTheConnectedAirline() async throws {
        FakeServer.answer(Self.deletion, 204, json: Data())
        FakeServer.answer("DELETE /airline/air1/token", 204, json: Data())

        try await signIn.deleteFlyFunAccount(airlineIsConnected: true)

        let weather = requests(to: "weather.test")
        XCTAssertEqual(weather.count, 1)
        XCTAssertEqual(weather.first?.httpMethod, "DELETE")
        XCTAssertEqual(weather.first?.url?.path, "/auth/account")
        XCTAssertEqual(weather.first?.value(forHTTPHeaderField: "Authorization"), "Bearer \(Self.flyfunToken)")
        XCTAssertFalse(flyfun.isSignedIn)
        XCTAssertNil(flyfun.tokenStore.token)
        XCTAssertNil(store.currentAirline)
        let boarding = requests(to: "boarding.test")
        XCTAssertEqual(boarding.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" }, ["DELETE /api/v1/airline/air1/token"],
                       "signed out, not deleted from here: the server does that")
    }

    func testAnAirlineThatIsNotConnectedGoesOn() async throws {
        FakeServer.answer(Self.deletion, 204, json: Data())

        try await signIn.deleteFlyFunAccount(airlineIsConnected: false)

        XCTAssertFalse(flyfun.isSignedIn)
        XCTAssertEqual(store.currentAirline?.airlineIdentifier, "air1")
        XCTAssertEqual(store.token, "ffb_test")
        XCTAssertTrue(requests(to: "boarding.test").isEmpty)
    }

    /// Checks that the deletion fails with this error and that nothing changed on the device
    func checkFails(with expected : FlyFunSignInError, line : UInt = #line) async {
        do {
            try await signIn.deleteFlyFunAccount(airlineIsConnected: true)
            XCTFail("did not throw", line: line)
        } catch {
            XCTAssertEqual(error as? FlyFunSignInError, expected, line: line)
        }
        XCTAssertTrue(flyfun.isSignedIn, line: line)
        XCTAssertEqual(flyfun.tokenStore.token, Self.flyfunToken, line: line)
        XCTAssertEqual(store.currentAirline?.airlineIdentifier, "air1", line: line)
        XCTAssertEqual(store.token, "ffb_test", line: line)
        XCTAssertTrue(requests(to: "boarding.test").isEmpty, line: line)
    }

    /// An ended session (401), a server that fails, and even another success: only 204 is "done"
    func testAnyOtherAnswerSignsOutOfNothing() async {
        for status in [200, 401, 403, 404, 500] {
            FakeServer.answer(Self.deletion, status, json: Data("{\"detail\": \"no\"}".utf8))
            await checkFails(with: .deletionRefused)
        }
    }

    func testNoAnswerSignsOutOfNothing() async {
        for code in [URLError.notConnectedToInternet, .timedOut] {
            FakeServer.answers[Self.deletion] = .failure(code)
            await checkFails(with: .deletionUnconfirmed)
        }
    }

    func testWithoutAFlyFunAccountNothingIsSent() async {
        flyfun.signOut()
        do {
            try await signIn.deleteFlyFunAccount(airlineIsConnected: true)
            XCTFail("did not throw")
        } catch {
            XCTAssertEqual(error as? FlyFunSignInError, .notSignedInToFlyFun)
        }
        XCTAssertTrue(FakeServer.requests.isEmpty)
        XCTAssertNotNil(store.currentAirline)
    }

    /// The confirmation says what happens to the airline, which depends on the connection
    func testTheConfirmationDependsOnTheConnection() {
        let connected = DeleteFlyFunAccountView.explanation(airlineIsConnected: true)
        let other = DeleteFlyFunAccountView.explanation(airlineIsConnected: false)
        XCTAssertNotEqual(connected, other)
        for text in [connected, other] {
            XCTAssertTrue(text.contains("FlyFun Weather"))
            XCTAssertTrue(text.contains("FlyFun Forms"))
        }
    }
}
