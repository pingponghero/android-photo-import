import Foundation

struct ProcessResult {
    var status: Int32
    var stdout: Data
    var stderr: Data
    var stderrString: String { String(decoding: stderr, as: UTF8.self) }
}

/// Written by one reader thread, read only after the DispatchGroup says it finished.
final class DataBox: @unchecked Sendable { var data = Data() }

/// Thread-safe "was cancelled" flag (the termination handler runs outside the Task).
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

/// Runs a command to completion. If the surrounding Swift Task is cancelled, the child
/// process is terminated, which is how the Cancel button stops an in-flight `adb pull`.
enum ProcessRunner {
    static func run(_ executable: URL, _ arguments: [String]) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let cancelled = CancelFlag()
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ProcessResult, Error>) in
                // Drain both pipes on background threads. If we waited for exit first, a child
                // that writes more than the pipe buffer would block forever.
                let group = DispatchGroup()
                let out = DataBox(), err = DataBox()
                group.enter()
                DispatchQueue.global().async {
                    out.data = outPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global().async {
                    err.data = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                process.terminationHandler = { p in
                    group.notify(queue: .global()) {
                        if cancelled.isSet {
                            cont.resume(throwing: CancellationError())
                        } else {
                            cont.resume(returning: ProcessResult(status: p.terminationStatus,
                                                                 stdout: out.data, stderr: err.data))
                        }
                    }
                }
                do { try process.run() } catch { cont.resume(throwing: error) }
            }
        } onCancel: {
            cancelled.set()
            if process.isRunning { process.terminate() }
        }
    }
}
