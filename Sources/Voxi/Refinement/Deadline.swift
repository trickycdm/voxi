import Foundation

/// A time limit that holds even when the work ignores cancellation. A task
/// group cannot do this: it waits for every child before returning.
enum Deadline {
    /// Runs `operation`, throwing `timeoutError` once `limit` has passed. The
    /// late operation is cancelled and left to finish on its own.
    static func run<T: Sendable>(
        _ limit: Duration,
        timeoutError: any Error,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let (stream, continuation) = AsyncThrowingStream<T, any Error>.makeStream()
        let work = Task {
            do {
                continuation.yield(try await operation())
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        let timer = Task {
            try await Task.sleep(for: limit)
            continuation.finish(throwing: timeoutError)
        }
        defer {
            work.cancel()
            timer.cancel()
        }
        for try await value in stream { return value }
        throw CancellationError()
    }
}
