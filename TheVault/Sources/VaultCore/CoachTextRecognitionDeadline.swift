import Foundation

/// Await optional local text recognition without waiting for a stalled worker.
public enum CoachTextRecognitionDeadline {
    public static func recognize(
        timeout: TimeInterval,
        work: @escaping @Sendable () -> [String],
        cancel: @escaping @Sendable () -> Void
    ) async -> [String] {
        let completion = Completion()
        let expire: @Sendable () -> Void = {
            if completion.finish(with: []) {
                // Framework cancellation can also block. The caller has already resumed.
                DispatchQueue.global(qos: .utility).async(execute: cancel)
            }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard completion.install(continuation) else { return }
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout, execute: expire)
                DispatchQueue.global(qos: .userInitiated).async {
                    if completion.isPending {
                        _ = completion.finish(with: work())
                    }
                }
            }
        } onCancel: {
            expire()
        }
    }

    private final class Completion: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<[String], Never>?
        private var finished = false

        var isPending: Bool { lock.withLock { !finished } }

        func install(_ continuation: CheckedContinuation<[String], Never>) -> Bool {
            let installed = lock.withLock {
                guard !finished else { return false }
                self.continuation = continuation
                return true
            }
            // The caller may have been cancelled before installing the continuation.
            if !installed { continuation.resume(returning: []) }
            return installed
        }

        func finish(with result: [String]) -> Bool {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return false
            }
            finished = true
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(returning: result)
            return true
        }
    }
}
