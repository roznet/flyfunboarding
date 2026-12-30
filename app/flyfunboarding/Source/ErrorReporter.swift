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
import OSLog

/// Shows the user why a server call failed: `MainView` presents `message` as an alert.
///
/// Screens read it from the environment. `shared` is the one the app puts there, and where
/// `run` reports: view models use `run`, they have no environment.
@Observable @MainActor
final class ErrorReporter {
    static let shared = ErrorReporter()

    var message : String? = nil

    func report(_ error : Error) {
        if error is CancellationError {
            return
        }
        Logger.ui.error("Reported to the user: \(error.localizedDescription)")
        self.message = error.localizedDescription
    }

    /// Runs `operation` on the main actor, and reports to the user the error it throws.
    /// The server calls it awaits run off the main actor.
    nonisolated static func run(_ operation : @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do {
                try await operation()
            }catch{
                ErrorReporter.shared.report(error)
            }
        }
    }
}

extension View {
    /// The alert for the errors `ErrorReporter` receives
    func reportsErrors(_ reporter : ErrorReporter) -> some View {
        self.alert(String(localized: "Something went wrong"),
                   isPresented: Binding(get: { reporter.message != nil },
                                        set: { if !$0 { reporter.message = nil } }),
                   presenting: reporter.message) { _ in
            Button(String(localized: "OK"), role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }
}
