//  MIT License
//
//  Created on 09/04/2023 for flyfunboardingTests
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



import XCTest
@testable import flyfunboarding

final class signatureTests: XCTestCase {
    
    struct Input : Codable {
        var id : String
        var signature : String
        var verified : Bool
        var publicKey : String
        var data : String
    }

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testSignature() throws {
        // an invented key pair (its private key was thrown away) and a signature made with it
        if let jsonFile = Bundle(for: type(of: self)).url(forResource: "signature_fixture", withExtension: "json") {
            let data = try Data(contentsOf: jsonFile)
            let decoder = JSONDecoder()
            let input = try decoder.decode(Input.self, from: data)
            if let sign = SignatureVerifier(publicKeyPemString: input.publicKey),
               let data = input.data.data(using: .utf8),
               let badData = "Bad".data(using: .utf8){
                XCTAssertEqual( sign.verifySignature(base64Signature: input.signature, data: data), .verified)
                XCTAssertEqual( sign.verifySignature(base64Signature: input.signature, string: input.data), .verified)
                XCTAssertNotEqual( sign.verifySignature(base64Signature: input.signature, data: badData), .verified)
            }else{
                XCTAssertTrue(false)
            }
        }else{
            XCTAssertTrue(false)
        }
    }
    
    func testValidate() throws {
        guard let keysFile = Bundle(for: type(of: self)).url(forResource: "sample_keys", withExtension: "json"),
              let sampleOldFile = Bundle(for: type(of: self)).url(forResource: "sample_validate_old", withExtension: "json"),
            let sampleNewFile = Bundle(for: type(of: self)).url(forResource: "sample_validate_new", withExtension: "json")
              
        else { XCTAssertTrue(false); return }
        let sampleOld = try JSONDecoder().decode(Ticket.Signature.self, from: try Data(contentsOf: sampleOldFile))
        let sampleNew = try JSONDecoder().decode(Ticket.Signature.self, from: try Data(contentsOf: sampleNewFile))
        let keys = try JSONDecoder().decode(Airline.Keys.self, from: try Data(contentsOf: keysFile))
        
        guard let verifier = keys.signatureVerifier else { XCTAssertTrue(false); return }
        XCTAssertFalse(sampleOld.canVerify)
        XCTAssertTrue(sampleNew.canVerify)
        let checkNew = sampleNew.verify(with: verifier)
        XCTAssertEqual(checkNew, .verified)
    }
}

final class signInTests: XCTestCase {
    typealias AppSettings = flyfunboarding.Settings
    let identifier = "001234.0123456789abcdef0123456789abcdef.1234"
    
    func testNonce() {
        // what the server computes: sha256(raw) in hex
        XCTAssertEqual(BoardingAppleNonce(raw: "abc").hashed, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let nonce = BoardingAppleNonce()
        XCTAssertEqual(nonce.raw.count, 64)
        XCTAssertNotEqual(nonce.raw, BoardingAppleNonce().raw)
    }
    
    func testSignInRequestAndResponse() throws {
        let body = try RemoteService.encoder.encode(Airline.SignIn(identityToken: "a.b.c", nonce: "raw", airlineName: "Test"))
        XCTAssertEqual(try JSONDecoder().decode([String:String].self, from: body),
                       ["identity_token": "a.b.c", "nonce": "raw", "airline_name": "Test"])
        
        // name not typed: not sent, so the airline keeps its own
        XCTAssertNil(Airline.nameToSend(typed: "My Airline", suggested: "My Airline"))
        XCTAssertEqual(Airline.nameToSend(typed: "Mine", suggested: "My Airline"), "Mine")
        let unnamed = try RemoteService.encoder.encode(Airline.SignIn(identityToken: "a.b.c", nonce: "raw", airlineName: nil))
        XCTAssertEqual(try JSONDecoder().decode([String:String].self, from: unnamed), ["identity_token": "a.b.c", "nonce": "raw"])
        
        let response = """
        {"airline_id": 12, "airline_identifier": "abcdef", "apple_identifier": "\(identifier)", "airline_name": "Test", "token": "ffb_x"}
        """
        let session = try RemoteService.decoder.decode(Airline.Session.self, from: Data(response.utf8))
        XCTAssertEqual(session.token, "ffb_x")
        XCTAssertEqual(session.airline.airlineName, "Test")
        XCTAssertTrue(session.airline.validAirline)
        
        // no token: not a session
        let old = response.replacingOccurrences(of: "\"ffb_x\"", with: "null")
        XCTAssertThrowsError(try RemoteService.decoder.decode(Airline.Session.self, from: Data(old.utf8)))
    }
    
    func testSessionExpired() {
        func expired(_ status: Int, _ path: String, method: String = "GET", sent: String? = "Bearer now") -> Bool {
            var request = URLRequest(url: URL(string: "https://example.com/api/v1/\(path)")!)
            request.httpMethod = method
            request.setValue(sent, forHTTPHeaderField: "Authorization")
            return RemoteService.isSessionExpired(status: status, request: request, bearer: "Bearer now", airlineIdentifier: "abc")
        }
        XCTAssertTrue(expired(401, "airline/abc/ticket/list"))
        XCTAssertTrue(expired(404, "airline/abc"))
        XCTAssertFalse(expired(404, "airline/abc/ticket/xyz"))
        XCTAssertFalse(expired(500, "airline/abc"))
        // sent before the last sign in, or the sign in itself
        XCTAssertFalse(expired(401, "airline/abc", sent: "Bearer before"))
        XCTAssertFalse(expired(401, "airline/create", method: "POST", sent: nil))
    }
    
    func testSessionInSettings() {
        // uses the simulator's keychain: put back what was there
        let saved = AppSettings.shared.currentAirline
        let savedToken = AppSettings.shared.accessToken
        defer {
            AppSettings.shared.currentAirline = nil
            if let saved = saved, let savedToken = savedToken {
                AppSettings.shared.signedIn(session: Airline.Session(airline: saved, token: savedToken))
            }
        }
        func airline(_ apple : String, _ identifier : String) -> Airline {
            return Airline(airlineName: "Test", appleIdentifier: apple, airlineId: 12, airlineIdentifier: identifier)
        }
        let first = airline(identifier, "first")
        
        // as left by a version without access token
        AppSettings.shared.currentAirline = nil
        AppSettings.shared.currentAirline = first
        XCTAssertNil(AppSettings.shared.currentAirline)
        XCTAssertNil(AppSettings.shared.authorizationBearer)
        
        AppSettings.shared.signedIn(session: Airline.Session(airline: first, token: "ffb_1"))
        XCTAssertEqual(AppSettings.shared.currentAirline?.airlineIdentifier, "first")
        XCTAssertEqual(AppSettings.shared.authorizationBearer, "Bearer ffb_1")
        
        // again without signing out: the new token replaces the old one
        AppSettings.shared.signedIn(session: Airline.Session(airline: first, token: "ffb_2"))
        XCTAssertEqual(AppSettings.shared.authorizationBearer, "Bearer ffb_2")
        
        // session expired: keeps the name, to sign in again
        AppSettings.shared.sessionExpired()
        XCTAssertNil(AppSettings.shared.currentAirline)
        XCTAssertEqual(AppSettings.shared.airlineName, "Test")
        
        // then with another Apple account
        AppSettings.shared.signedIn(session: Airline.Session(airline: airline("001234.other.1234", "second"), token: "ffb_3"))
        XCTAssertEqual(AppSettings.shared.currentAirline?.appleIdentifier, "001234.other.1234")
        XCTAssertEqual(AppSettings.shared.currentAirline?.airlineIdentifier, "second")
        XCTAssertEqual(AppSettings.shared.authorizationBearer, "Bearer ffb_3")
        
        // sign out: forgets the token
        AppSettings.shared.currentAirline = nil
        XCTAssertNil(AppSettings.shared.accessToken)
    }
}
