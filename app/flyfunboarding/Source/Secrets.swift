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

extension Secrets {
    private var flyfunBaseUrlString : String {
        #if targetEnvironment(simulator)
        #warning("Using local website in the simulator")
        return self["flyfun_base_url_simulator"] ?? self["flyfun_base_url"] ?? ""
        #else
        return self["flyfun_base_url"] ?? ""
        #endif
    }

    private var flyfunApiVersion : String {
        return self["flyfun_api_version"] ?? "v1"
    }

    public var flyfunApiUrl : URL {
        return URL(string: "\(flyfunBaseUrlString)/api/\(flyfunApiVersion)/")!
    }

    public var flyfunPagesUrl : URL {
        return URL(string: "\(flyfunBaseUrlString)/pages/")!
    }

    /// FlyFun Weather, where the app signs in to FlyFun (#24). Only FlyFun sign-in, tickets
    /// and flight import go there, through `FlyFunAccount`; never a boarding call.
    public var flyfunWeatherUrl : URL {
        #if targetEnvironment(simulator)
        let string = self["flyfun_weather_url_simulator"] ?? self["flyfun_weather_url"]
        #else
        let string = self["flyfun_weather_url"]
        #endif
        return URL(string: string ?? "https://weather.flyfun.aero")!
    }

    // Legacy accessor for compatibility during migration
    public var flyfunBaseUrl : URL {
        return flyfunApiUrl
    }
}
