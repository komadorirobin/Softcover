import SwiftUI
import UIKit

/// Supplies the presenting view's window without selecting an arbitrary connected scene.
struct AuthenticationWindowReader: UIViewRepresentable {
    let onChange: (UIWindow?) -> Void

    func makeUIView(context: Context) -> WindowView {
        let view = WindowView()
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: WindowView, context: Context) {
        uiView.onChange = onChange
    }

    final class WindowView: UIView {
        var onChange: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Avoid changing SwiftUI state during its view-update pass.
            let attachedWindow = window
            DispatchQueue.main.async { [weak self] in
                guard self?.window === attachedWindow else { return }
                self?.onChange?(attachedWindow)
            }
        }
    }
}
