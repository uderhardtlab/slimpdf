import Foundation

/// Runs blocking work on a thread of its own, so a stop request does not have to wait for it.
/// Some waits cannot be interrupted: a file that is being fetched from the cloud, a large copy from a slow disk.
/// On a stop request the caller walks away at once. The work is told through `stopped` and ends when it next looks.
enum Abandonable {
    static func run<T>(isCancelled: @escaping @Sendable () -> Bool, poll: Double = 0.05,
                       _ work: @escaping @Sendable (_ stopped: @escaping @Sendable () -> Bool) throws -> T) throws -> T {
        let outcome = Locked<Result<T, Error>?>(nil)
        let left = Locked(false)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            let result = Result { try work { left.value || isCancelled() } }
            outcome.update { $0 = result }
            done.signal()
        }
        thread.name = "Slim blocking work"
        thread.start()
        while done.wait(timeout: .now() + poll) == .timedOut {
            if isCancelled() {
                left.update { $0 = true }
                throw SlimError.cancelled
            }
        }
        guard let result = outcome.value else { throw SlimError.toolFailed("blocking work ended without a result") }
        return try result.get()
    }
}
