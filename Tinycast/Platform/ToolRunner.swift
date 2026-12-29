import Darwin
import Foundation

/// Drained as it arrives, so a tool outwriting the pipe buffer cannot wedge.
enum ToolRunner {
    struct Result: Sendable {
        let status: Int32
        let output: String

        var succeeded: Bool { status == 0 }

        /// The tail, which is where a tool puts the actual error.
        var tail: String {
            let lines = output.split(separator: "\n").suffix(8)
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "no output" : text
        }
    }

    private static let forceKillGrace: Duration = .milliseconds(800)

    /// A nil `timeout` never kills: the tool may be waiting on a person rather than wedged.
    static func run(
        _ executable: URL, _ arguments: [String], timeout: TimeInterval? = 120,
        currentDirectory: URL? = nil, maxOutputBytes: Int? = nil
    ) async throws -> Result {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let collector = OutputCollector(maxBytes: maxOutputBytes)
        let termination = TerminationGuard()
        let reader = pipe.fileHandleForReading
        Self.setNonBlocking(reader)
        reader.readabilityHandler = { handle in
            if collector.drain(handle) { handle.readabilityHandler = nil }
        }

        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in
                termination.markFinished()
                reader.readabilityHandler = nil
                let output = collector.finish(reader)
                continuation.resume(returning: Result(status: finished.terminationStatus, output: output))
            }
            do {
                try process.run()
            } catch {
                // The handler never fires for a process that never started, so resume here instead.
                termination.markFinished()
                reader.readabilityHandler = nil
                collector.close(reader)
                process.terminationHandler = nil
                continuation.resume(throwing: error)
                return
            }
            guard let timeout else { return }
            let timer = Task {
                do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                guard termination.terminate(process) else { return }
                do { try await Task.sleep(for: forceKillGrace) } catch { return }
                termination.forceKill(process)
            }
            termination.setTimeoutTask(timer)
        }
    }

    /// Non-blocking reads let post-exit draining finish even if a grandchild keeps the pipe open.
    private static func setNonBlocking(_ handle: FileHandle) {
        let fd = handle.fileDescriptor
        guard fd >= 0 else { return }
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    }
}

/// Serializes timeout signals against exit so SIGKILL never targets a reaped or reused PID.
private final class TerminationGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var timeoutTask: Task<Void, Never>?

    func setTimeoutTask(_ task: Task<Void, Never>) {
        lock.lock()
        let alreadyFinished = finished
        if !alreadyFinished { timeoutTask = task }
        lock.unlock()
        if alreadyFinished { task.cancel() }
    }

    func markFinished() {
        lock.lock()
        finished = true
        let task = timeoutTask
        timeoutTask = nil
        lock.unlock()
        task?.cancel()
    }

    func terminate(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, process.isRunning else { return false }
        process.terminate()
        return true
    }

    func forceKill(_ process: Process) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, process.isRunning else { return }
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        _ = Darwin.kill(pid, SIGKILL)
    }
}

/// Read from the pipe's queue and the termination handler, so the lock is load-bearing.
private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int?
    private var buffer = Data()
    private var truncated = false
    private var closed = false

    init(maxBytes: Int?) {
        self.maxBytes = maxBytes
    }

    /// Drains all ready bytes without blocking; returns true on EOF or after `finish`.
    func drain(_ handle: FileHandle) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return true }
        return drainLocked(handle)
    }

    /// Final drain and handle close, serialized against any in-flight `readabilityHandler`.
    func finish(_ handle: FileHandle) -> String {
        lock.lock()
        defer { lock.unlock() }
        if !closed {
            _ = drainLocked(handle)
            closed = true
            try? handle.close()
        }
        return decodeLocked()
    }

    func close(_ handle: FileHandle) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        try? handle.close()
    }

    private func drainLocked(_ handle: FileHandle) -> Bool {
        let fd = handle.fileDescriptor
        guard fd >= 0 else { return true }
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count > 0 {
                absorbLocked(chunk, count: count)
            } else if count == 0 {
                return true
            } else if errno == EINTR {
                continue
            } else {
                return false
            }
        }
    }

    private func decodeLocked() -> String {
        let bytes = alignedUTF8Slice()
        // Latin-1 cannot fail, so other encodings still reach the user.
        return String(bytes: bytes, encoding: .utf8)
            ?? String(bytes: buffer, encoding: .isoLatin1) ?? ""
    }

    /// Buffers bytes, not text: a read landing mid-character would decode to a replacement.
    private func absorbLocked(_ chunk: [UInt8], count: Int) {
        guard count > 0 else { return }
        let slice = chunk.prefix(count)
        guard let maxBytes else {
            buffer.append(contentsOf: slice)
            return
        }
        guard maxBytes > 0 else {
            buffer.removeAll(keepingCapacity: false)
            truncated = true
            return
        }
        if count >= maxBytes {
            buffer = Data(slice.suffix(maxBytes))
            truncated = true
        } else if buffer.count + count > maxBytes {
            let overflow = buffer.count + count - maxBytes
            buffer.removeFirst(overflow)
            buffer.append(contentsOf: slice)
            truncated = true
        } else {
            buffer.append(contentsOf: slice)
        }
    }

    /// Drops up to three leading UTF-8 continuation bytes left behind by prefix trimming.
    private func alignedUTF8Slice() -> Data.SubSequence {
        guard truncated, !buffer.isEmpty else { return buffer[...] }
        var start = buffer.startIndex
        let limit = min(
            buffer.endIndex,
            buffer.index(start, offsetBy: 3, limitedBy: buffer.endIndex) ?? buffer.endIndex)
        while start < limit, (buffer[start] & 0xC0) == 0x80 {
            buffer.formIndex(after: &start)
        }
        return buffer[start...]
    }
}
