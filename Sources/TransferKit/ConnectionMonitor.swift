import Foundation

/// Watches the phone connection and reports CHANGES (not every poll), so the UI can react
/// to "plugged in", "tapped Allow", "unplugged" without the user pressing anything.
public enum ConnectionMonitor {
    public static func states(every interval: Duration = .seconds(2),
                              provider: @escaping @Sendable () async -> ConnectionState) -> AsyncStream<ConnectionState> {
        AsyncStream { continuation in
            let task = Task {
                var last: ConnectionState?
                while !Task.isCancelled {
                    let state = await provider()
                    if state != last { continuation.yield(state); last = state }
                    try? await Task.sleep(for: interval)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
