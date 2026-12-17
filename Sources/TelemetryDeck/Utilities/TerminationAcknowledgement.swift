import Foundation

/// Lets the thread that posts a termination event wait until the subscriber has handled it.
final class TerminationAcknowledgement: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)

    /// Marks the termination event as handled, releasing the waiting thread.
    func acknowledge() {
        semaphore.signal()
    }

    fileprivate func wait(timeout: TimeInterval) -> Bool {
        semaphore.wait(timeout: .now() + timeout) == .success
    }
}

extension AsyncStream.Continuation where Element == LifecycleEvent {
    /// Yields a termination event, then blocks the calling thread until the subscriber has handled it or `timeout` seconds pass.
    ///
    /// The process exits as soon as the termination notification's observers return, so blocking keeps it alive while the
    /// subscriber persists its state. The timeout keeps termination from hanging on a subscriber that does not finish.
    /// Returns `true` if the subscriber handled the event in time.
    @discardableResult
    func yieldTermination(timeout: TimeInterval = 2) -> Bool {
        let acknowledgement = TerminationAcknowledgement()
        guard case .enqueued = yield(.termination(acknowledgement)) else { return false }
        return acknowledgement.wait(timeout: timeout)
    }
}
