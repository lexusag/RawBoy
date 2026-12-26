import Foundation

/**
 * One photo at full resolution at a time: the 100% view, a copy being saved and the export screen's size estimate each hold
 * hundreds of megabytes. Whoever comes later waits for its turn.
 */
@MainActor
final class FullPhotoGate {
    /** A turn; left once, however often [leave] is called. */
    @MainActor
    final class Place {
        private var gate: FullPhotoGate?
        fileprivate init(_ gate: FullPhotoGate) { self.gate = gate }

        func leave() {
            gate?.next()
            gate = nil
        }
    }

    private(set) var taken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async -> Place {
        if taken { await withCheckedContinuation { waiting.append($0) } }
        taken = true
        return Place(self)
    }

    /** The turn goes straight to the next one: nobody can slip in between. */
    private func next() {
        if waiting.isEmpty { taken = false } else { waiting.removeFirst().resume() }
    }
}
