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
        let collector = try OutputCollector(reader: pipe.fileHandleForReading, maxBytes: maxOutputBytes)
        let termination = TerminationGuard()

        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in
                termination.markFinished()
                let status = finished.terminationStatus
                collector.finish(keepDraining: timeout == nil) { output in
                    continuation.resume(returning: Result(status: status, output: output))
                }
            }
            do {
                try process.run()
            } catch {
                // The handler never fires for a process that never started, so resume here instead.
                termination.markFinished()
                collector.cancel()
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

/// One serial queue owns the buffer and the lifetime of the nonblocking read descriptor.
private final class OutputCollector: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.tinycast.tool-output", qos: .utility)
    private let source: any DispatchSourceRead
    private let maxBytes: Int?
    private var buffer = Data()
    private var truncated = false
    private var discarding = false

    init(reader: FileHandle, maxBytes: Int?) throws {
        self.maxBytes = maxBytes
        let fd = reader.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        // Keep one reader alive until EOF even when a background job outlives its shell.
        source.setEventHandler { [self] in drain() }
        source.setCancelHandler { try? reader.close() }
        source.activate()
    }

    func cancel() {
        source.cancel()
    }

    func finish(keepDraining: Bool, completion: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            drain()
            if !keepDraining { source.cancel() }
            let output = decode()
            buffer = Data()
            discarding = true
            completion(output)
        }
    }

    private func drain() {
        guard !source.isCancelled else { return }
        var chunk = [UInt8](repeating: 0, count: 8192)
        // More than a full pipe, but a continuous writer must yield the queue to finish().
        for _ in 0..<16 {
            let count = Darwin.read(Int32(source.handle), &chunk, chunk.count)
            if count > 0 {
                if !discarding { absorb(chunk, count: count) }
            } else if count < 0, errno == EINTR {
                continue
            } else if count < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                return
            } else {
                source.cancel()
                return
            }
        }
    }

    private func decode() -> String {
        let bytes = alignedUTF8Slice()
        // Latin-1 cannot fail, so other encodings still reach the user.
        return String(bytes: bytes, encoding: .utf8)
            ?? String(bytes: buffer, encoding: .isoLatin1) ?? ""
    }

    /// Buffers bytes, not text: a read landing mid-character would decode to a replacement.
    private func absorb(_ chunk: [UInt8], count: Int) {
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
