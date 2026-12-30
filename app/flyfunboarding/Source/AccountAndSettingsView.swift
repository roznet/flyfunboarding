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
import RZUtilsSwiftUI
import OSLog

struct AccountAndSettingsView: View {
    @Environment(AccountModel.self) private var account
    @Environment(FlyFunAccount.self) private var flyfun
    @Environment(ErrorReporter.self) private var errors
    @Environment(\.remoteService) private var remote
    @Environment(\.dismiss) var dismiss
    @State private var isPresentingConfirm : Bool = false
    /// What Sign in with Apple is asked for in the FlyFun section
    private enum AppleStep { case connect, disconnect }
    @State private var appleStep : AppleStep? = nil
    /// The FlyFun account is being deleted: nothing else on this screen meanwhile
    @State private var deletingFlyFun : Bool = false
    @State private var flyfunDeleted : Bool = false
    @State var airlineViewModel = AirlineViewModel()
    var body : some View {
        VStack {
            HStack {
                Spacer()
                Button("Done") {
                    dismiss()
                }.padding([.top,.trailing])
            }
            ScrollView {
                VStack {
                    Image("FlyFunLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 150, height: 150)
                        .foregroundColor(.accentColor)
                    Text(String(localized: "Welcome to FlyFun Boarding"))
                        .font(.title)
                        .bold()
                        .multilineTextAlignment(.center)
                    
                    VStack {
                        Text("Edit your airline's Name")
                        ToggledTextField(text: $airlineViewModel.airlineName, image: nil, action: update)
                    }.padding()
                    HStack {
                        Toggle(isOn: $airlineViewModel.customLabelEnabled){
                            HStack {
                                Text("Custom Label")
                                TextField("Custom Label", text: $airlineViewModel.customLabel)
                                    .standardStyle()
                                    .onChange(of: airlineViewModel.customLabel) {
                                        _,_ in
                                        self.airlineViewModel.settingsChanged(remote: self.remote)
                                    }
                            
                            }
                            .foregroundColor(self.airlineViewModel.customLabelEnabled ? .primary : .secondary)
                            .disabled(!self.airlineViewModel.customLabelEnabled)
                        }
                        .onChange(of: airlineViewModel.customLabelEnabled){
                            _,_ in
                            self.airlineViewModel.settingsChanged(remote: self.remote)
                        }
                            
                    }.padding([.trailing,.leading])
                    VStack {
                        ColorPicker("Boarding Pass Color", selection: $airlineViewModel.bgColor)
                            .onChange(of: airlineViewModel.bgColor) {
                                _,_ in
                                self.airlineViewModel.settingsChanged(remote: self.remote)
                            }
                        ColorPicker("Label Color", selection: $airlineViewModel.labelColor)
                            .onChange(of: airlineViewModel.labelColor) {
                                _,_ in
                                self.airlineViewModel.settingsChanged(remote: self.remote)
                            }
                        ColorPicker("Text Color", selection: $airlineViewModel.textColor)
                            .onChange(of: airlineViewModel.textColor) {
                                _,_ in
                                self.airlineViewModel.settingsChanged(remote: self.remote)
                            }
                    }.padding()
                }
                flyfunSection.padding()
                Spacer()
                VStack {
                    Text(String(localized: "You can sign out or delete your airline and all its data. Deleting your data can't be undone.")).multilineTextAlignment(.center)
                    HStack {
                        Spacer()
                        Button("Delete Airline", role: .destructive) {
                            self.isPresentingConfirm = true
                        }
                        .standardButton()
                        .padding(.trailing)
                        .confirmationDialog("Are you sure?", isPresented: $isPresentingConfirm){
                            Button("Delete Airline", role: .destructive) {
                                deleteAction()
                            }
                        } message: {
                            Text("This deletes your airline with its aircraft, flights, passengers and tickets. It can't be undone. Your FlyFun account isn't deleted.")
                        }
                        Button("Signout", action: signOut).standardButton()
                        Spacer()
                    }
                    Spacer()
                }
                HStack {
                    VStack {
                        Text("Label").foregroundColor(self.airlineViewModel.labelColor)
                        Text("Name").foregroundColor(self.airlineViewModel.textColor)
                    }
                }
                .padding()
                .background(self.airlineViewModel.bgColor)
                .cornerRadius(15)
                Spacer()
            }
        }
        .disabled(deletingFlyFun)
        .interactiveDismissDisabled(deletingFlyFun)
        .task {
            self.airlineViewModel.retrieveSettings(remote: self.remote)
        }
    }
    
    /// FlyFun (#24): an airline from before 4.0 is connected to the FlyFun account here, so
    /// that signing in with FlyFun finds it, on this phone and on others
    @ViewBuilder
    private var flyfunSection : some View {
        VStack(spacing: 12) {
            Text(String(localized: "FlyFun account")).font(.headline)
            if let step = self.appleStep {
                AppleConfirmView(explanation: step == .connect
                                 ? String(localized: "Sign in with Apple again to confirm that this airline is yours.")
                                 : String(localized: "Sign in with Apple to disconnect your airline from FlyFun. Every device using it will have to sign in again."),
                                 confirmed: { self.confirmed(step, $0) },
                                 cancelled: { self.appleStep = nil })
            } else if self.account.isLinkedToFlyFun && self.flyfun.isSignedIn {
                Text(String(localized: "Your airline is connected to your FlyFun account."))
                    .multilineTextAlignment(.center)
                // an airline made by FlyFun has no Apple id, so no other way in
                if self.account.currentAirline?.appleIdentifier.isEmpty == false {
                    Button(String(localized: "Disconnect")) {
                        self.appleStep = .disconnect
                    }
                    .font(.footnote)
                }
            } else if self.flyfun.isSignedIn {
                Text(String(localized: "Connect your airline to your FlyFun account, so that signing in with FlyFun finds it."))
                    .multilineTextAlignment(.center)
                Button(String(localized: "Connect")) {
                    self.connect()
                }
                .buttonStyle(.borderedProminent)
                Button(String(localized: "Use another FlyFun account")) {
                    self.flyfun.signOut()
                }
                .font(.footnote)
            } else {
                if self.flyfunDeleted {
                    Text(String(localized: "Your FlyFun account has been deleted.")).bold()
                }
                Text(String(localized: "Sign in with your FlyFun account to connect your airline to it."))
                    .multilineTextAlignment(.center)
                FlyFunSignInView {
                    self.flyfunDeleted = false
                    if !self.account.isLinkedToFlyFun {
                        self.connect()
                    }
                }
            }
            if self.flyfun.isSignedIn && self.appleStep == nil {
                DeleteFlyFunAccountView(deleting: $deletingFlyFun) {
                    self.flyfunDeleted = true
                }
            }
        }
    }

    private func connect() {
        let signIn = FlyFunSignIn(flyfun: self.flyfun, remote: self.remote)
        Task { @MainActor in
            do {
                try await signIn.linkCurrentAirline()
            } catch FlyFunSignInError.needsApple {
                self.appleStep = .connect
            } catch {
                self.errors.report(error)
            }
        }
    }

    private func confirmed(_ step : AppleStep, _ proof : AppleProof) {
        let signIn = FlyFunSignIn(flyfun: self.flyfun, remote: self.remote)
        Task { @MainActor in
            do {
                switch step {
                case .connect: try await signIn.linkCurrentAirline(with: proof)
                case .disconnect: try await signIn.unlinkCurrentAirline(with: proof)
                }
                self.appleStep = nil
            } catch {
                self.errors.report(error)
            }
        }
    }

    func signOut() {
        // AccountModel, the service's store, shows the sign in screen. FlyFun too: signing out
        // here signs out of this app on this phone
        self.flyfun.signOut()
        Task { await self.remote.signOut() }
    }
    func update() {
        Logger.ui.info("Update name")
        self.airlineViewModel.updateAirline(remote: self.remote)
    }
    
    func deleteAction() {
        ErrorReporter.run {
            try await self.remote.deleteCurrentAirline()
            self.account.currentAirline = nil
        }
    }
}

struct AirlineSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        AccountAndSettingsView().previewEnvironment()
    }
}
