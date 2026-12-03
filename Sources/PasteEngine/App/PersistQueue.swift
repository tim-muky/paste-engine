import Foundation

/// Runs async persistence operations strictly in FIFO order (unstructured Tasks alone could reorder
/// two saves of the same record and leave a stale version on disk).
@MainActor
final class PersistQueue {
    private var tail: Task<Void, Never>?

    func enqueue(_ operation: @escaping @Sendable () async -> Void) {
        let previous = tail
        tail = Task {
            await previous?.value
            await operation()
        }
    }

    /// Waits until everything enqueued so far has finished.
    func drain() async {
        await tail?.value
    }
}
