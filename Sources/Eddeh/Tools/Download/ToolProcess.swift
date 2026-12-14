import Foundation

/// Runs a command line tool off the main thread. Lines of its output go to
/// `onLine` as they come (yt-dlp's progress); everything it printed is in
/// the result. Cancelling the task interrupts the tool (SIGINT, as ⌃C
/// would, so yt-dlp stops cleanly), then terminates it if it lingers.
enum ToolProcess {
    struct Result: Sendable {
        let status: Int32
        /// Standard output, unless lines were streamed to `onLine`.
        let output: String
        let errors: String
    }

    static func run(_ executable: URL, _ arguments: [String], environment: [String: String]? = nil,
                    directory: URL? = nil, onLine: (@Sendable (String) -> Void)? = nil) async -> Result {
        let box = Box()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let directory { process.currentDirectoryURL = directory }
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice

        out.fileHandleForReading.readabilityHandler = { handle in
            box.addOutput(handle.availableData, onLine: onLine)
        }
        err.fileHandleForReading.readabilityHandler = { handle in
            box.addErrors(handle.availableData, onLine: onLine)
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result, Never>) in
                process.terminationHandler = { process in
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    box.addOutput(out.fileHandleForReading.readDataToEndOfFile(), onLine: onLine)
                    box.addErrors(err.fileHandleForReading.readDataToEndOfFile(), onLine: onLine)
                    box.flush(onLine: onLine)
                    continuation.resume(returning: box.result(status: process.terminationStatus))
                }
                do {
                    try process.run()
                    box.started(process)
                } catch {
                    process.terminationHandler = nil
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: Result(status: -1, output: "", errors: error.localizedDescription))
                }
            }
        } onCancel: {
            box.stop()
        }
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var output = Data()
        private var errors = Data()
        private var pending = Data()
        private var pendingErrors = Data()
        private var process: Process?
        private var cancelled = false

        func started(_ process: Process) {
            lock.lock()
            self.process = process
            let stopNow = cancelled
            lock.unlock()
            if stopNow { stop() }
        }

        func stop() {
            lock.lock()
            cancelled = true
            let process = self.process
            lock.unlock()
            guard let process, process.isRunning else { return }
            process.interrupt()
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                if process.isRunning { process.terminate() }
            }
        }

        /// Cuts complete lines off the front of `buffer`.
        private static func takeLines(_ buffer: inout Data) -> [String] {
            var lines: [String] = []
            // yt-dlp ends progress lines with \n (--newline); \r too, to be safe.
            while let index = buffer.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                let line = buffer[buffer.startIndex..<index]
                buffer.removeSubrange(buffer.startIndex...index)
                if !line.isEmpty { lines.append(String(decoding: line, as: UTF8.self)) }
            }
            return lines
        }

        func addOutput(_ data: Data, onLine: (@Sendable (String) -> Void)?) {
            guard !data.isEmpty else { return }
            lock.lock()
            guard onLine != nil else {
                output.append(data)
                lock.unlock()
                return
            }
            pending.append(data)
            let lines = Self.takeLines(&pending)
            lock.unlock()
            lines.forEach { onLine?($0) }
        }

        /// Errors are kept for the result; with `onLine`, their lines are
        /// streamed too (yt-dlp may print progress on either stream).
        func addErrors(_ data: Data, onLine: (@Sendable (String) -> Void)?) {
            guard !data.isEmpty else { return }
            lock.lock()
            errors.append(data)
            var lines: [String] = []
            if onLine != nil {
                pendingErrors.append(data)
                lines = Self.takeLines(&pendingErrors)
            }
            lock.unlock()
            lines.forEach { onLine?($0) }
        }

        func flush(onLine: (@Sendable (String) -> Void)?) {
            lock.lock()
            let rest = [pending, pendingErrors].filter { !$0.isEmpty }
            pending = Data()
            pendingErrors = Data()
            lock.unlock()
            if let onLine { rest.forEach { onLine(String(decoding: $0, as: UTF8.self)) } }
        }

        func result(status: Int32) -> Result {
            lock.lock()
            defer { lock.unlock() }
            return Result(status: status, output: String(decoding: output, as: UTF8.self),
                          errors: String(decoding: errors, as: UTF8.self))
        }
    }
}
