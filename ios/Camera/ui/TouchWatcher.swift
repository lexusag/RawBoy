import SwiftUI
import UIKit

/**
 * Hears of every finger on the window, sheets included, without taking any touch from anybody: what idle power saving
 * counts as the camera being used.
 */
struct TouchWatcher: UIViewRepresentable {
    let onTouch: (_ down: Bool) -> Void

    func makeUIView(context: Context) -> Host { Host(onTouch: onTouch) }
    func updateUIView(_ view: Host, context: Context) { view.setOnTouch(onTouch) }

    final class Host: UIView {
        private let recognizer: Recognizer

        init(onTouch: @escaping (Bool) -> Void) {
            recognizer = Recognizer(onTouch: onTouch)
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        func setOnTouch(_ onTouch: @escaping (Bool) -> Void) { recognizer.onTouch = onTouch }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
        }
    }

    /** Never recognizes: it watches the touches and fails when the last one lifts. */
    fileprivate final class Recognizer: UIGestureRecognizer {
        var onTouch: (Bool) -> Void
        private var down = Set<UITouch>()

        init(onTouch: @escaping (Bool) -> Void) {
            self.onTouch = onTouch
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            down.formUnion(touches)
            onTouch(true)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }

        private func lift(_ touches: Set<UITouch>) {
            down.subtract(touches)
            if down.isEmpty {
                onTouch(false)
                state = .failed
            }
        }

        override func reset() {
            super.reset()
            if !down.isEmpty {
                down = []
                onTouch(false)
            }
        }

        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    }
}
