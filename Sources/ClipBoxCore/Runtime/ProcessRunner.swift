import Foundation
import Darwin

struct ProcessResult: Equatable, Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

public enum ProcessRunnerError: Error, LocalizedError, Sendable {
    case launchFailed(String)
    case timedOut
    case outputLimitExceeded

    public var errorDescription: String? {
        switch self {
        case .launchFailed: "Could not launch the external tool. Check its installation and permissions."
        case .timedOut: "The external tool timed out. Check the connection and retry with a smaller scan."
        case .outputLimitExceeded: "The scan exceeded the memory limit. Retry with a smaller scan range."
        }
    }
}

// Process, pipe buffers and cancellation are shared only under these locks.
private final class ProcessControl: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stopped = false
    private var failure: ProcessRunnerError?

    func start(_ process: Process) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { throw CancellationError() }
        try process.run()
        self.process = process
    }

    func stop(_ failure: ProcessRunnerError? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }
        stopped = true
        self.failure = failure
        guard let process, process.isRunning else { return }
        // SIGINT lets yt-dlp and gallery-dl stop their own children (such as ffmpeg) and keep
        // resumable partial files; a tool that ignores it is killed shortly afterwards.
        process.interrupt()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            lock.lock()
            defer { lock.unlock() }
            if self.process === process, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    func finish() throws {
        lock.lock()
        defer { lock.unlock() }
        process = nil
        if let failure { throw failure }
        if stopped { throw CancellationError() }
    }
}

/// Collects a bounded copy of one stream and hands complete lines to an observer as they arrive.
private final class PipeCapture: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private let onLine: (@Sendable (String) -> Void)?
    private var data = Data()
    private var pending = Data()

    init(limit: Int, onLine: (@Sendable (String) -> Void)?) {
        self.limit = limit
        self.onLine = onLine
    }

    /// Returns false when the stream no longer fits in the limit.
    func append(_ chunk: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let remaining = max(0, limit - data.count)
        data.append(chunk.prefix(remaining))
        if let onLine {
            pending.append(chunk)
            // curl redraws its meter with carriage returns, so both separators end a line.
            while let end = pending.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                if end > pending.startIndex {
                    onLine(String(decoding: pending[pending.startIndex..<end], as: UTF8.self))
                }
                pending.removeSubrange(pending.startIndex...end)
            }
        }
        return chunk.count <= remaining
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

enum ProcessRunner {
    /// Runs a tool to completion. Cancelling the task or reaching the timeout stops the child.
    static func run(
        executable: URL, arguments: [String],
        environment: [String: String] = ExternalTool.childEnvironment(),
        standardInput: Data? = nil, timeout: TimeInterval?,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        let control = ProcessControl()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try runBlocking(
                            executable: executable, arguments: arguments, environment: environment,
                            standardInput: standardInput, timeout: timeout, onLine: onLine, control: control
                        )
                    })
                }
            }
        } onCancel: { control.stop() }
    }

    private static func runBlocking(
        executable: URL, arguments: [String], environment: [String: String],
        standardInput: Data?, timeout: TimeInterval?,
        onLine: (@Sendable (String) -> Void)?, control: ProcessControl
    ) throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        let output = Pipe(), errors = Pipe(), input = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input
        do { try control.start(process) }
        catch is CancellationError { throw CancellationError() }
        catch { throw ProcessRunnerError.launchFailed(executable.lastPathComponent) }

        let watchdog = DispatchWorkItem { control.stop(.timedOut) }
        if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog) }
        defer { watchdog.cancel() }

        let group = DispatchGroup()
        // A child may exit before reading its input; EPIPE must not terminate ClipBox.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let stdout = PipeCapture(limit: 256 * 1024 * 1024, onLine: onLine)
        let stderr = PipeCapture(limit: 1024 * 1024, onLine: onLine)
        for (pipe, capture, required) in [(output, stdout, true), (errors, stderr, false)] {
            group.enter()
            DispatchQueue.global().async {
                defer { try? pipe.fileHandleForReading.close(); group.leave() }
                while let chunk = try? pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
                    if !capture.append(chunk), required { control.stop(.outputLimitExceeded) }
                }
            }
        }
        group.enter()
        DispatchQueue.global().async {
            defer { try? input.fileHandleForWriting.close(); group.leave() }
            if let standardInput { try? input.fileHandleForWriting.write(contentsOf: standardInput) }
        }
        process.waitUntilExit()
        group.wait()
        try control.finish()
        return ProcessResult(exitCode: process.terminationStatus, stdout: stdout.text, stderr: stderr.text)
    }
}
