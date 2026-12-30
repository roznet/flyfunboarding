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

import SwiftUI
import FlyFunCommon

/// What changed on the server, so that the screens that show it load it again: an edit
/// screen calls the `...Changed()` of what it changed, and a list watches the counter with
/// `.onChange`. Replaces the NotificationCenter notifications of 3.x.
@Observable @MainActor
final class DataChanges {
    private(set) var aircraft : Int = 0
    private(set) var flights : Int = 0
    private(set) var tickets : Int = 0

    func aircraftChanged() { self.aircraft += 1 }
    func flightsChanged() { self.flights += 1 }
    func ticketsChanged() { self.tickets += 1 }
}

extension EnvironmentValues {
    /// The boarding server. `FlyFunBoardingApp` sets the app's own, whose session store is
    /// the `AccountModel` in the environment; the default is for previews.
    @Entry var remoteService : RemoteService = .shared
    @Entry var airportLookup : AirportLookup = .shared
}

extension View {
    /// What every screen reads from the environment, for previews
    @MainActor
    func previewEnvironment() -> some View {
        self.environment(AccountModel())
            .environment(FlyFunAccount(tokenStore: InMemoryBearerTokenStore()))
            .environment(DataChanges())
            .environment(ErrorReporter.shared)
    }
}
