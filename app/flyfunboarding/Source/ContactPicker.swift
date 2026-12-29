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
import ContactsUI

/// Shows the system contact picker while `isPresented` is true, and calls `onSelect` with the
/// contact chosen.
///
/// `CNContactPickerViewController` has to be presented by a view controller: as the content of
/// a SwiftUI sheet it shows nothing. So this is an empty view controller that presents it.
/// Replaces the one from the SwiftUIKit package, which the app no longer uses.
struct ContactPicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var onSelect: (CNContact) -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        return UIViewController()
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        if isPresented {
            let canPresent = host.presentedViewController == nil || host.presentedViewController?.isBeingDismissed == true
            guard coordinator.picker == nil, canPresent else { return }
            let picker = CNContactPickerViewController()
            picker.delegate = coordinator
            coordinator.picker = picker
            host.present(picker, animated: true)
        } else if let picker = coordinator.picker {
            // closed from the app rather than by the user in the picker
            coordinator.picker = nil
            picker.dismiss(animated: true)
        }
    }

    func makeCoordinator() -> Coordinator {
        return Coordinator(parent: self)
    }

    final class Coordinator: NSObject, CNContactPickerDelegate {
        var parent: ContactPicker
        /// The picker on screen, nil once it is closed
        var picker: CNContactPickerViewController?

        init(parent: ContactPicker) {
            self.parent = parent
        }

        // The picker closes itself before calling either of these

        func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
            self.picker = nil
            parent.isPresented = false
        }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
            self.picker = nil
            parent.isPresented = false
            parent.onSelect(contact)
        }
    }
}
