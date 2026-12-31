import Foundation
import Darwin

/// Two consecutive incremental snapshots must agree with one full read.
/// A second full read distinguishes moving input from a stable discrepancy.
enum SnapshotCheck {
    enum Failure: Error { case mismatch([String]), changing([String]) }

    static func verify<Value: Equatable>(_ original: [String:Value],
                                        incremental: () throws -> [String:Value],
                                        full: () throws -> [String:Value]) throws {
        var baseline = original
        var matched = 0
        var changes = 0
        while matched < 2 {
            let next = try incremental()
            let differences = Set(baseline.keys).union(next.keys).filter { baseline[$0] != next[$0] }.sorted()
            if differences.isEmpty { matched += 1; continue }
            let refreshed = try full()
            let stable = differences.filter { baseline[$0] == refreshed[$0] }
            if !stable.isEmpty { throw Failure.mismatch(stable) }
            changes += 1
            if changes > 2 { throw Failure.changing(differences) }
            baseline = refreshed
            matched = 0
        }
    }
}

/// Keep pipe I/O off the caller so even a wedged child or an unclosed pipe
/// cannot hold the dashboard in its refreshing state indefinitely.
enum NodeRunner {
    enum Failure: Error { case timeout, failed }

    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        func store(_ value: Data?) { lock.withLock { data = value } }
        func read() -> Data? { lock.withLock { data } }
    }

    static func run(executable: String, arguments: [String], input: Data? = nil,
                    timeout: TimeInterval = 30, environment: [String:String] = [:],
                    maxBytes: Int? = nil) throws -> Data {
        try Task.checkCancellation()
        let process = Process(), output = Pipe(), pipe = input.map { _ in Pipe() }
        process.executableURL = URL(fileURLWithPath: executable)
        #if PERSONAL
        process.arguments = arguments
        #else
        // The local readers and tokenizer do not need network or subprocess
        // access. Only the database reader writes private temporary snapshots.
        var permissions = ["--permission", "--allow-fs-read=*"]
        if let temporary = environment["TMPDIR"] {
            permissions.append("--allow-fs-write=" + temporary)
        }
        process.arguments = permissions + arguments
        #endif
        process.environment = environment
        process.qualityOfService = .utility
        process.standardInput = pipe ?? FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = DispatchTime.now() + timeout
        if let input, let pipe {
            let writer = pipe.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global(qos: .utility).async {
                defer { try? writer.close() }
                try? writer.write(contentsOf: input)
            }
        }
        let value = Output(), done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            if let maxBytes {
                let stream = output.fileHandleForReading
                var bytes = Data()
                do {
                    while bytes.count <= maxBytes,
                          let chunk = try stream.read(upToCount: min(65_536, maxBytes - bytes.count + 1)),
                          !chunk.isEmpty { bytes.append(chunk) }
                    if bytes.count <= maxBytes { value.store(bytes) }
                } catch { }
                try? stream.close()
            } else {
                value.store(try? output.fileHandleForReading.readToEnd())
            }
            process.waitUntilExit()
            done.signal()
        }
        while done.wait(timeout: min(deadline, .now() + .milliseconds(100))) == .timedOut {
            guard Task.isCancelled || DispatchTime.now() >= deadline else { continue }
            if process.isRunning {
                process.terminate()
                if done.wait(timeout: .now() + .milliseconds(250)) == .timedOut, process.isRunning {
                    _ = kill(process.processIdentifier, SIGKILL)
                }
            }
            try Task.checkCancellation()
            throw Failure.timeout
        }
        try Task.checkCancellation()
        guard process.terminationReason == .exit, process.terminationStatus == 0,
              let data = value.read() else { throw Failure.failed }
        return data
    }
}

/// A single fixed set of sources per process. The scanner waits on stdin
/// between requests. No timer, socket or on-disk cache is needed.
final class ScanSession: @unchecked Sendable {
    private let lock = NSLock()
    private let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("Readout-" + UUID().uuidString)
    private var child: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var arguments: [String] = []

    deinit { stop() }

    private func stop() {
        try? input?.close()
        try? output?.close()
        if let child, child.isRunning { child.terminate() }
        child = nil
        input = nil
        output = nil
    }

    func read(node: String, arguments args: [String], environment: [String:String],
              timeout: TimeInterval = 30) throws -> Data {
        try lock.withLock {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: temporary) }
            do {
                if child?.isRunning != true || arguments != args {
                    stop()
                    let process = Process(), request = Pipe(), response = Pipe()
                    process.executableURL = URL(fileURLWithPath: node)
                    process.arguments = ["--permission", "--allow-fs-read=*", "--allow-fs-write=" + temporary.path] + args
                    var env = environment
                    env["TMPDIR"] = temporary.path
                    process.environment = env
                    process.qualityOfService = .utility
                    process.standardInput = request
                    process.standardOutput = response
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    child = process
                    input = request.fileHandleForWriting
                    output = response.fileHandleForReading
                    arguments = args
                }
                guard let input, let output else { throw NodeRunner.Failure.failed }
                _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
                try input.write(contentsOf: Data("refresh\n".utf8))
                let deadline = DispatchTime.now() + timeout
                var response = Data()
                var buffer = [UInt8](repeating: 0, count: 65536)
                var fd = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
                while DispatchTime.now() < deadline {
                    try Task.checkCancellation()
                    let status = poll(&fd, 1, 200)
                    if status == 0 || (status < 0 && errno == EINTR) { continue }
                    guard status > 0 else { throw NodeRunner.Failure.failed }
                    // Read only currently available bytes. The pipe remains open
                    // after a short final block, so a read-to-length would stall.
                    let count = Darwin.read(fd.fd, &buffer, buffer.count)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0, response.count + count <= 64 * 1024 * 1024 else { throw NodeRunner.Failure.failed }
                    response.append(buffer, count: count)
                    if response.last == 10 { return response }
                }
                throw NodeRunner.Failure.timeout
            } catch {
                // Do not leave a partial response for the next request.
                stop()
                throw error
            }
        }
    }
}
