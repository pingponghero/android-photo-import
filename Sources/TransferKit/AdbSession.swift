import Foundation

/// One run of the app's relationship with adb: owns the transport and remembers whether WE
/// started the adb server, so quitting only stops a server we started (never the user's own).
public final class AdbSession: @unchecked Sendable {
    public let adbURL: URL
    public private(set) var transport: AdbTransport
    private let startedServer: Bool

    public init(adbURL: URL, port: Int = 5037) {
        self.adbURL = adbURL
        self.startedServer = !AdbTransport.isServerRunning(port: port)
        self.transport = AdbTransport(adbURL: adbURL, serverPort: port)
    }

    /// Current connection state; also pins the transport to the phone when exactly one is connected.
    public func currentState() async -> ConnectionState {
        do {
            let state = try await transport.connectionState()
            if case .connected(let d) = state { transport.serial = d.serial }
            return state
        } catch {
            return .adbError("\(error)")
        }
    }

    /// Synchronous so it is safe to call while the app is terminating.
    public func shutdown() {
        guard startedServer else { return }
        let p = Process()
        p.executableURL = adbURL
        p.arguments = ["-P", String(transport.serverPort), "kill-server"]
        try? p.run()
        p.waitUntilExit()
    }
}
