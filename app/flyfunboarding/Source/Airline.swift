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

struct Airline: Codable{
    let airlineName : String
    let appleIdentifier : String
    let airlineId : Int?
    let airlineIdentifier : String?

    enum CodingKeys: String, CodingKey {
        case airlineName = "airline_name"
        case appleIdentifier = "apple_identifier"
        case airlineId = "airline_id"
        case airlineIdentifier = "airline_identifier"
    }
   
    init() {
        self.airlineName = ""
        self.appleIdentifier = ""
        self.airlineId = nil
        self.airlineIdentifier = nil
    }
   
    init(airlineName : String, appleIdentifier : String, airlineId : Int?, airlineIdentifier : String?) {
        self.airlineId = airlineId
        self.appleIdentifier = appleIdentifier
        self.airlineName = airlineName
        self.airlineIdentifier = airlineIdentifier
    }
    var validAirline : Bool {
        if self.airlineIdentifier != nil, let airlineId = self.airlineId, airlineId > 0 {
            return true
        }
        return false
    }
    
    func with(newName: String) -> Airline {
        return Airline(airlineName: newName, appleIdentifier: self.appleIdentifier, airlineId: self.airlineId, airlineIdentifier: self.airlineIdentifier)
    }
    
    /// Body of airline/create, and of airline/unlink (without a name)
    struct SignIn : Codable {
        let identityToken : String
        let nonce : String
        /// nil keeps the name the airline already has
        let airlineName : String?
        
        enum CodingKeys: String, CodingKey {
            case identityToken = "identity_token"
            case nonce
            case airlineName = "airline_name"
        }
    }
    
    /// Body of airline/flyfun (issue #22): a FlyFun ticket, valid 60 s, used once
    struct FlyFunSignIn : Codable {
        let ticket : String
        /// nil keeps the name the airline already has
        let airlineName : String?

        enum CodingKeys: String, CodingKey {
            case ticket
            case airlineName = "airline_name"
        }
    }

    /// Body of airline/{id}/link
    struct Link : Codable {
        let ticket : String
    }

    /// Name to send at sign in: only one that the user typed. The one suggested may be our
    /// default, or out of date, and would replace the airline's real name.
    static func nameToSend(typed: String, suggested: String) -> String? {
        return typed == suggested ? nil : typed
    }
    
    /// Response of airline/create: the airline's fields and the access token
    struct Session : Codable {
        let airline : Airline
        let token : String
        
        enum CodingKeys: String, CodingKey {
            case token
        }
        init(airline: Airline, token: String) {
            self.airline = airline
            self.token = token
        }
        init(from decoder: Decoder) throws {
            self.airline = try Airline(from: decoder)
            self.token = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .token)
        }
        func encode(to encoder: Encoder) throws {
            try self.airline.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(self.token, forKey: .token)
        }
    }
    
    /// Body of the rename request
    struct Rename : Codable {
        let airlineName : String
        
        enum CodingKeys: String, CodingKey {
            case airlineName = "airline_name"
        }
    }
    
    struct Keys : Codable {
        let baseName : String
        let publicKey : String
        
        var signatureVerifier : SignatureVerifier? { return SignatureVerifier(publicKeyPemString: self.publicKey) }
    }
}


