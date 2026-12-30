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
import RZUtilsSwift
import OSLog

extension Settings {
    var authorizationBearer : String? {
        return self.accessToken.map { "Bearer \($0)" }
    }
}

extension String {
    var shortenedPoint : String {
        let components = self.components(separatedBy: "/").map { $0.count < 12 ? $0 : $0.prefix(5)+".."+$0.suffix(5) }
        return components.joined(separator: "/")
    }
}

/// Why a call to the boarding server failed. The message is meant for the user.
enum RemoteError : LocalizedError, Equatable {
    /// No airline signed in on this device
    case notSignedIn
    /// The object lacks what the call needs (an identifier), or the request couldn't be built
    case invalidRequest
    /// No answer: offline, timeout, server down
    case unreachable
    /// The server doesn't accept our access token any more: the app now asks to sign in again
    case sessionExpired
    /// The server answered with an error status
    case server(status: Int)
    /// The server answered something the app can't read
    case unexpectedResponse

    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return String(localized: "Sign in to your airline first.")
        case .invalidRequest:
            return String(localized: "The request couldn't be prepared.")
        case .unreachable:
            return String(localized: "Couldn't reach the server. Check your connection and try again.")
        case .sessionExpired:
            return String(localized: "Your session has ended. Please sign in again.")
        case .server(let status):
            return String(localized: "The server refused the request (error \(status)).")
        case .unexpectedResponse:
            return String(localized: "The server's answer couldn't be read.")
        }
    }
}

/// Where RemoteService keeps the session: `Settings.shared` in the app, a stand-in in tests.
protocol RemoteSessionStore : AnyObject {
    var currentAirline : Airline? { get set }
    var airlineIdentifier : String? { get }
    var authorizationBearer : String? { get }
    var airlinePublicKey : String { get set }
    func signedIn(session: Airline.Session)
    func sessionExpired()
    /// The airline is now known to be linked to the FlyFun account on this device (#24)
    func linkedToFlyFun(airlineIdentifier: String)
    /// Its owner took it back from the FlyFun account
    func unlinkedFromFlyFun()
}

extension RemoteSessionStore {
    func linkedToFlyFun(airlineIdentifier: String) {}
    func unlinkedFromFlyFun() {}
}

/// Every call to the boarding server.
///
/// Calls are `async throws`: a failure throws a `RemoteError`, which the caller shows to the
/// user (`ErrorReporter`).
final class RemoteService {
    /// For tests and previews. The app makes its own, with its `AccountModel` as the store,
    /// and puts it in the environment (`\.remoteService`).
    static let shared = RemoteService()

    let baseUrl : URL
    let store : RemoteSessionStore
    /// Our own session, never `URLSession.shared` nor FlyFun's: flyfun-common's
    /// `RollingBearerSession` puts the FlyFun token on every request it sends, whatever the
    /// host, and that token must never reach the boarding server.
    let session : URLSession

    init(baseUrl : URL = Secrets.shared.flyfunApiUrl,
         store : RemoteSessionStore = AccountModel(),
         session : URLSession = RemoteService.ownSession()) {
        self.baseUrl = baseUrl
        self.store = store
        self.session = session
        Logger.net.info("Connected to \(baseUrl)")
    }

    /// No cookies at all: the FlyFun cookie's domain (`.flyfun.aero`) covers this server too,
    /// and `URLSession.shared`, which flyfun-common's sign-in uses, shares the cookie storage
    /// of a default session
    static func ownSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return URLSession(configuration: configuration)
    }

    static let decoder : JSONDecoder = {
        let rv = JSONDecoder()
        rv.dateDecodingStrategy = .iso8601
        return rv
    }()

    static let encoder : JSONEncoder = {
        let rv = JSONEncoder()
        rv.dateEncodingStrategy = .iso8601
        return rv
    }()

    //MARK: - url and request helpers

    /// `airline/<identifier>/<api>` for the signed in airline, `airline/<identifier>` for the
    /// airline itself
    private func airlinePoint(_ api : String = "") throws -> String {
        guard let airlineIdentifier = self.store.currentAirline?.airlineIdentifier
        else { throw RemoteError.notSignedIn }
        return api.isEmpty ? "airline/\(airlineIdentifier)" : "airline/\(airlineIdentifier)/\(api)"
    }

    /// `bearer` replaces the session's token, for linking the airline a 3.x install used
    /// (`FlyFunSignIn`)
    private func request(point : String, method : String, body : Encodable? = nil, authorized : Bool = true, bearer explicitBearer : String? = nil) throws -> URLRequest {
        guard let url = URL(string: point, relativeTo: self.baseUrl)?.absoluteURL
        else { throw RemoteError.invalidRequest }

        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body = body {
            do {
                request.httpBody = try RemoteService.encoder.encode(body)
            }catch{
                Logger.net.error("Failed to encode json \(error)")
                throw RemoteError.invalidRequest
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if authorized {
            guard let bearer = explicitBearer ?? self.store.authorizationBearer
            else { throw RemoteError.notSignedIn }
            request.setValue(bearer, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// True if the response says that our access token or our airline is gone, as opposed to
    /// a network problem or a response to a request sent before the last sign in.
    static func isSessionExpired(status: Int, request: URLRequest, bearer: String?, airlineIdentifier: String?) -> Bool {
        guard let bearer = bearer,
              request.value(forHTTPHeaderField: "Authorization") == bearer
        else { return false }

        if status == 401 {
            return true
        }
        // the airline itself, not one of its objects
        return status == 404 && request.httpMethod == "GET" && request.url?.lastPathComponent == airlineIdentifier
    }

    /// Sends the request, and returns the body of a 200 response
    /// `expiresSession: false` for `link`, whose 401 may be about the ticket, not the token
    private func send(_ request : URLRequest, expiresSession : Bool = true) async throws -> Data {
        let point = request.url?.path.shortenedPoint ?? ""
        let data : Data
        let response : URLResponse
        do {
            (data, response) = try await self.session.data(for: request)
        }catch{
            Logger.net.error("\(request.httpMethod ?? "") \(point) failed with error \(error)")
            throw RemoteError.unreachable
        }
        guard let httpResponse = response as? HTTPURLResponse
        else { throw RemoteError.unexpectedResponse }

        guard httpResponse.statusCode == 200 else {
            // the message is the server's error text: no data from the request
            let message = String(data: data.prefix(200), encoding: .utf8) ?? ""
            Logger.net.error("\(request.httpMethod ?? "") \(point) failed with status \(httpResponse.statusCode) \(message)")
            if expiresSession && Self.isSessionExpired(status: httpResponse.statusCode,
                                     request: request,
                                     bearer: self.store.authorizationBearer,
                                     airlineIdentifier: self.store.airlineIdentifier) {
                Logger.net.error("Session expired, need to sign in again")
                self.store.sessionExpired()
                throw RemoteError.sessionExpired
            }
            // several requests at once: another one's 401 ended the session just before
            if expiresSession && httpResponse.statusCode == 401
                && request.value(forHTTPHeaderField: "Authorization") != nil
                && self.store.authorizationBearer == nil {
                throw RemoteError.sessionExpired
            }
            throw RemoteError.server(status: httpResponse.statusCode)
        }
        return data
    }

    private func decode<Type : Decodable>(_ data : Data, point : String) throws -> Type {
        do {
            return try RemoteService.decoder.decode(Type.self, from: data)
        }catch{
            Logger.net.error("Failed to decode \(point.shortenedPoint) with error: \(error)")
            throw RemoteError.unexpectedResponse
        }
    }

    private func get<Type : Decodable>(_ point : String) async throws -> Type {
        let data = try await self.send(try self.request(point: point, method: "GET"))
        Logger.net.info("retrieved \(point.shortenedPoint)")
        return try self.decode(data, point: point)
    }

    private func post<Type : Decodable>(_ point : String, _ object : Encodable, authorized : Bool = true) async throws -> Type {
        let data = try await self.send(try self.request(point: point, method: "POST", body: object, authorized: authorized))
        Logger.net.info("registered \(point.shortenedPoint)")
        return try self.decode(data, point: point)
    }

    private func delete(_ point : String) async throws {
        _ = try await self.send(try self.request(point: point, method: "DELETE"))
        Logger.net.info("deleted \(point.shortenedPoint)")
    }

    private func identifier(_ value : String?) throws -> String {
        guard let value = value else { throw RemoteError.invalidRequest }
        return value
    }

    //MARK: - Airline

    /// Create the airline of the Apple user, or get it back if it already exists, and start
    /// the session.
    @discardableResult
    func signIn(identityToken: String, nonce: BoardingAppleNonce, airlineName: String?) async throws -> Airline {
        let signIn = Airline.SignIn(identityToken: identityToken, nonce: nonce.raw, airlineName: airlineName)
        let session : Airline.Session = try await self.post("airline/create", signIn, authorized: false)
        guard session.airline.validAirline
        else {
            Logger.net.error("Failed to sign in: invalid airline")
            throw RemoteError.unexpectedResponse
        }
        Logger.net.info("Signed in")
        self.store.signedIn(session: session)
        return session.airline
    }

    /// FlyFun sign-in (issue #24): the airline of the FlyFun user whose ticket this is, found
    /// or made by the server. Not started: `FlyFunSignIn` decides, then calls `adopt`.
    /// No Authorization header: the ticket is the proof, and the FlyFun token never comes here.
    func flyfunSession(ticket : String, airlineName : String?) async throws -> Airline.Session {
        let body = Airline.FlyFunSignIn(ticket: ticket, airlineName: airlineName)
        let session : Airline.Session
        do {
            session = try await self.post("airline/flyfun", body, authorized: false)
        } catch RemoteError.server(status: 404) {
            // FLYFUN_SIGNIN is off on this server
            throw FlyFunSignInError.notAvailable
        }
        guard session.airline.validAirline else {
            Logger.net.error("Failed to sign in with FlyFun: invalid airline")
            throw RemoteError.unexpectedResponse
        }
        return session
    }

    /// Links an airline to the FlyFun user of the ticket, with that airline's own `ffb_` token,
    /// issued in the last minutes: with an older one the server wants the owner to sign in with
    /// Apple again first (`needsApple`), and nothing changed
    func link(airlineIdentifier : String, token : String, ticket : String) async throws -> Airline {
        let request = try self.request(point: "airline/\(airlineIdentifier)/link", method: "POST",
                                       body: Airline.Link(ticket: ticket), bearer: "Bearer \(token)")
        do {
            let airline : Airline = try self.decode(try await self.send(request, expiresSession: false), point: "airline/link")
            self.store.linkedToFlyFun(airlineIdentifier: airlineIdentifier)
            return airline
        } catch RemoteError.server(let status) where status == 401 || status == 404 {
            // 401 is a refused ticket or token, 404 FLYFUN_SIGNIN off or the airline gone: only
            // forget the token once the airline itself refuses it
            if try await self.tokenWorks(airlineIdentifier: airlineIdentifier, token: token) {
                throw status == 401 ? FlyFunSignInError.ticketRefused : FlyFunSignInError.notAvailable
            }
            if self.store.authorizationBearer == "Bearer \(token)" {
                self.store.sessionExpired()
            }
            throw FlyFunSignInError.oldTokenRefused
        } catch RemoteError.server(status: 403) {
            throw FlyFunSignInError.needsApple
        } catch RemoteError.server(status: 409) {
            throw FlyFunSignInError.linkedElsewhere
        }
    }

    /// Takes the airline of this Apple user back from the FlyFun account it is linked to. The
    /// server ends all the airline's sessions, on every device, and gives a new one.
    func unlink(identityToken: String, nonce: BoardingAppleNonce) async throws {
        let proof = Airline.SignIn(identityToken: identityToken, nonce: nonce.raw, airlineName: nil)
        let session : Airline.Session = try await self.post("airline/unlink", proof, authorized: false)
        guard session.airline.validAirline else { throw RemoteError.unexpectedResponse }
        Logger.net.info("Airline disconnected from FlyFun")
        self.store.unlinkedFromFlyFun()
        self.store.signedIn(session: session)
    }

    /// Whether the airline accepts this token (GET of the airline, nothing changed)
    private func tokenWorks(airlineIdentifier : String, token : String) async throws -> Bool {
        let request = try self.request(point: "airline/\(airlineIdentifier)", method: "GET", bearer: "Bearer \(token)")
        do {
            _ = try await self.send(request, expiresSession: false)
            return true
        } catch RemoteError.server(status: 401), RemoteError.server(status: 404) {
            return false
        }
    }

    /// Start the session `FlyFunSignIn` chose
    func adopt(session : Airline.Session) {
        Logger.net.info("Signed in with FlyFun")
        self.store.signedIn(session: session)
        if let identifier = session.airline.airlineIdentifier {
            self.store.linkedToFlyFun(airlineIdentifier: identifier)
        }
    }

    @discardableResult
    func renameCurrentAirline(name: String) async throws -> Airline {
        let airline : Airline = try await self.post(try self.airlinePoint(), Airline.Rename(airlineName: name))
        self.store.currentAirline = airline
        return airline
    }

    /// Signs out here whatever happens, and asks the server to revoke this device's token.
    func signOut() async {
        if let point = try? self.airlinePoint("token"),
           let request = try? self.request(point: point, method: "DELETE") {
            // forget the session first: the user sees the sign in screen at once. If the
            // revoke fails (offline), the token stays valid on the server until it expires;
            // send() logs it
            self.store.currentAirline = nil
            _ = try? await self.send(request)
        }else{
            self.store.currentAirline = nil
        }
    }

    func retrieveCurrentAirline() async throws -> Airline {
        return try await self.get(try self.airlinePoint())
    }

    /// Fetches the airline's public key, and remembers it to check tickets
    func retrieveAndCheckCurrentAirlineKeys() async throws {
        let keys : Airline.Keys = try await self.get(try self.airlinePoint("keys"))
        let existing = self.store.airlinePublicKey
        if existing == "" {
            Logger.app.info("Registered new public key")
        }else if keys.publicKey != existing {
            // This is not intended to be the most secure app: we only log it, but here
            // we should invalidate the validation of tickets
            Logger.app.error("Keys changed!")
        }
        self.store.airlinePublicKey = keys.publicKey
    }

    func deleteCurrentAirline() async throws {
        try await self.delete(try self.airlinePoint())
    }

    func retrieveAirlineSettings() async throws -> Airline.Settings {
        return try await self.get(try self.airlinePoint("settings"))
    }

    @discardableResult
    func updateAirlineSettings(settings : Airline.Settings) async throws -> Airline.Settings {
        return try await self.post(try self.airlinePoint("settings"), settings)
    }

    //MARK: - Aircrafts

    func retrieveAircraftList() async throws -> [Aircraft] {
        return try await self.get(try self.airlinePoint("aircraft/list"))
    }

    /// Creates the aircraft, or updates it if it has an identifier
    func registerAircraft(aircraft: Aircraft) async throws -> Aircraft {
        return try await self.post(try self.airlinePoint("aircraft/create"), aircraft)
    }

    func deleteAircraft(aircraft: Aircraft) async throws {
        let aircraftId = try self.identifier(aircraft.aircraft_identifier)
        try await self.delete(try self.airlinePoint("aircraft/\(aircraftId)"))
    }

    //MARK: - Passengers

    func retrievePassengerList() async throws -> [Passenger] {
        return try await self.get(try self.airlinePoint("passenger/list"))
    }

    /// Creates the passenger, or updates it if it has an identifier
    @discardableResult
    func registerPassenger(passenger : Passenger) async throws -> Passenger {
        return try await self.post(try self.airlinePoint("passenger/create"), passenger)
    }

    //MARK: - Flights

    /// All flights, or those of one aircraft
    func retrieveFlightList(aircraft : Aircraft? = nil) async throws -> [Flight] {
        if let aircraftId = aircraft?.aircraft_identifier {
            return try await self.get(try self.airlinePoint("aircraft/\(aircraftId)/flights"))
        }
        return try await self.get(try self.airlinePoint("flight/list"))
    }

    func scheduleFlight(flight: Flight) async throws -> Flight {
        let aircraftId = try self.identifier(flight.aircraft.aircraft_identifier)
        return try await self.post(try self.airlinePoint("flight/plan/\(aircraftId)"), flight)
    }

    func amendFlight(flight: Flight) async throws -> Flight {
        let flightId = try self.identifier(flight.flight_identifier)
        return try await self.post(try self.airlinePoint("flight/amend/\(flightId)"), flight)
    }

    func deleteFlight(flight: Flight) async throws {
        let flightId = try self.identifier(flight.flight_identifier)
        try await self.delete(try self.airlinePoint("flight/\(flightId)"))
    }

    //MARK: - Tickets

    /// All tickets, or those of one flight, or of one passenger
    func retrieveTicketList(flight: Flight? = nil, passenger: Passenger? = nil) async throws -> [Ticket] {
        var api = "ticket/list"
        if let flight_identifier = flight?.flight_identifier {
            api = "flight/\(flight_identifier)/tickets"
        }else if let passenger_identifier = passenger?.passenger_identifier {
            api = "passenger/\(passenger_identifier)/tickets"
        }
        return try await self.get(try self.airlinePoint(api))
    }

    func deleteTicket(ticket: Ticket) async throws {
        let ticketId = try self.identifier(ticket.ticket_identifier)
        try await self.delete(try self.airlinePoint("ticket/\(ticketId)"))
    }

    /// Issues the ticket, or updates it if it was issued already
    func issueTicket(ticket : Ticket) async throws -> Ticket {
        let flightId = try self.identifier(ticket.flight.flight_identifier)
        let passengerId = try self.identifier(ticket.passenger.passenger_identifier)
        return try await self.post(try self.airlinePoint("ticket/issue/\(flightId)/\(passengerId)"), ticket)
    }

    /// The ticket a scanned boarding pass is for, if its signature is valid
    func verifyTicket(signature: Ticket.Signature) async throws -> Ticket {
        return try await self.post(try self.airlinePoint("ticket/verify"), signature)
    }
}
