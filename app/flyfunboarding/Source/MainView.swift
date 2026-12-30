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


import SwiftUI
import AuthenticationServices
import OSLog


struct MainView: View {
    @Environment(AccountModel.self) private var account
    @Environment(ErrorReporter.self) private var errors
    
    var body: some View {
        content
            .reportsErrors(errors)
            .onAppear {
                self.account.checkWelcome()
            }
    }
    
    @ViewBuilder
    private var content: some View {
        switch account.status {
        case .signedIn where account.showsWelcome, .notSignedIn where account.showsWelcome:
            // in place of the screens, not over them: they don't load or sign in meanwhile
            WelcomeView(isSignedIn: account.status == .signedIn) {
                self.account.welcomeRead()
            }
        case .signedIn:
            AirlineView()
        case .notSignedIn:
            InitialSigninView()
        case .unknown:
            VStack {
                Spacer()
                Text("Checking account status")
                ProgressView()
                Spacer()
            }
        }
    }
}

struct ContentView_Previews: PreviewProvider {
    
    static var previews: some View {
        MainView().previewEnvironment()
    }
}
