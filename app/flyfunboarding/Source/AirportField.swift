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
import SwiftUI
import CoreLocation
import RZFlight
import OSLog
struct AirportField: View {
    @Environment(\.airportLookup) private var airportLookup
    
    var labelText : LocalizedStringKey
    @Binding var icao : String
    @State private var name : String = ""
    
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(self.labelText)
                .standardFieldLabel()
            NavigationLink(destination: AirportPicker(search: icao) { picked in self.icao = picked }){
                VStack {
                    TextField("ICAO", text: .constant(icao))
                        .standardStyle()
                        .disabled(true)
                    Text(name)
                        .standardInfo()
                }
            }
        }
        .task(id: icao) {
            // on appear, after a pick, and after the flight swaps its airports
            self.name = await self.airportLookup.airport(icao: self.icao)?.name ?? ""
        }
    }
}


struct AirportPicker_Previews: PreviewProvider {
    static var previews: some View {
        AirportPicker(search: "EGTF") { _ in }.previewEnvironment()
    }
}
