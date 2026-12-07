import Foundation
import Darwin

/// A private temporary input file whose path replaces one argument at launch.
/// The runner owns its lifetime, including cleanup after failure/cancellation.
public struct ProcessArgumentFile: Hashable, Sendable {
    public let argumentIndex: Int
    public let contents: Data

    public init(argumentIndex: Int, contents: Data) {
        self.argumentIndex = argumentIndex
        self.contents = contents
    }
}

public enum ProcessOutputRetention: Hashable, Sendable {
    case all
    case standardError
    case none

    fileprivate func retains(_ stream: ProcessOutputStream) -> Bool {
        self == .all || (self == .standardError && stream == .standardError)
    }
}

public struct ProcessInvocation: Hashable, Sendable {
    public let executableURL: URL
    public let arguments: [String]
    public let currentDirectoryURL: URL?
    /// Values are merged over the inherited environment unless inheritance is
    /// explicitly disabled for an external tool.
    public let environment: [String: String]
    public let inheritsEnvironment: Bool
    public var standardInput: Data?
    public let argumentFiles: [ProcessArgumentFile]
    /// Optional per-stream output bound. Excess output is drained and discarded,
    /// then the invocation throws instead of returning a partial success.
    public let outputByteLimit: Int?
    /// Streaming consumers may retain only errors or no output. Callbacks still
    /// receive the allowed bytes and finish before run returns.
    public let outputRetention: ProcessOutputRetention

    public init(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL? = nil,
        environment: [String: String] = [:],
        standardInput: Data? = nil,
        argumentFiles: [ProcessArgumentFile] = [],
        outputByteLimit: Int? = nil,
        outputRetention: ProcessOutputRetention = .all,
        inheritsEnvironment: Bool = true
    ) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.currentDirectoryURL = currentDirectoryURL
        self.environment = environment
        self.inheritsEnvironment = inheritsEnvironment
        self.standardInput = standardInput
        self.argumentFiles = argumentFiles
        self.outputByteLimit = outputByteLimit
        self.outputRetention = outputRetention
    }
}

public enum ProcessTermination: Hashable, Sendable {
    case exit
    case uncaughtSignal
}

public enum ProcessOutputStream: Hashable, Sendable {
    case standardOutput
    case standardError
}

public struct ProcessOutputChunk: Hashable, Sendable {
    public let stream: ProcessOutputStream
    public let data: Data

    public init(stream: ProcessOutputStream, data: Data) {
        self.stream = stream
        self.data = data
    }
}

public struct ProcessResult: Hashable, Sendable {
    public let terminationStatus: Int32
    public let terminationReason: ProcessTermination
    public let standardOutput: Data
    public let standardError: Data

    public init(
        terminationStatus: Int32,
        terminationReason: ProcessTermination,
        standardOutput: Data,
        standardError: Data
    ) {
        self.terminationStatus = terminationStatus
        self.terminationReason = terminationReason
        self.standardOutput = standardOutput
        self.standardError = standardError
    }

    public var succeeded: Bool {
        terminationReason == .exit && terminationStatus == 0
    }

    public var standardOutputString: String {
        String(decoding: standardOutput, as: UTF8.self)
    }

    public var standardErrorString: String {
        String(decoding: standardError, as: UTF8.self)
    }
}

public enum ProcessRunnerError: Error, LocalizedError, Equatable, Sendable {
    case invalidInvocation(String)
    case launchFailed(String)
    case outputLimitExceeded(Int)
    case outputReadFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case let .invalidInvocation(reason):
            return "Invalid process invocation: \(reason)"
        case let .launchFailed(reason):
            return "Unable to launch process: \(reason)"
        case let .outputLimitExceeded(limit):
            return "Process output exceeded the \(limit)-byte limit."
        case let .outputReadFailed(code):
            return "Unable to read process output: \(POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription)"
        }
    }
}

public protocol ProcessRunning: Sendable {
    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult
    func run(
        _ invocation: ProcessInvocation,
        onOutput: @escaping @Sendable (ProcessOutputChunk) -> Void
    ) async throws -> ProcessResult
}

public extension ProcessRunning {
    /// Keeps existing runners and test doubles compatible. Real process runners
    /// should override this overload to deliver output while the child runs.
    func run(
        _ invocation: ProcessInvocation,
        onOutput: @escaping @Sendable (ProcessOutputChunk) -> Void
    ) async throws -> ProcessResult {
        let result = try await run(invocation)
        if !result.standardOutput.isEmpty {
            onOutput(ProcessOutputChunk(stream: .standardOutput, data: result.standardOutput))
        }
        if !result.standardError.isEmpty {
            onOutput(ProcessOutputChunk(stream: .standardError, data: result.standardError))
        }
        return result
    }
}

/// Executes commands with a literal UTF-8 argv array; no shell is involved.
/// macOS Foundation.Process decomposes Unicode arguments before launch, so use
/// posix_spawn to preserve the exact working-copy spelling reported by SVN.
///
/// stdout and stderr are drained concurrently so a verbose SVN command cannot
/// deadlock after filling a pipe. Cancelling the calling task terminates the
/// child process and its verified process group, then throws `CancellationError`.
public struct ProcessRunner: ProcessRunning, Sendable {
    public init() {}

    public func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        try await execute(invocation, onOutput: nil)
    }

    /// Callbacks are serialized on background pipe-reader threads and finish
    /// before this method returns. Keep handlers short; no per-chunk tasks or
    /// unbounded event queue are created by the runner.
    public func run(
        _ invocation: ProcessInvocation,
        onOutput: @escaping @Sendable (ProcessOutputChunk) -> Void
    ) async throws -> ProcessResult {
        try await execute(invocation, onOutput: onOutput)
    }

    private func execute(
        _ invocation: ProcessInvocation,
        onOutput: (@Sendable (ProcessOutputChunk) -> Void)?
    ) async throws -> ProcessResult {
        try Self.validate(invocation)
        try Task.checkCancellation()

        let state = RunningProcessState()
        return try await withTaskCancellationHandler {
            // Waiting for a child and reading its pipes block threads. Keep them
            // off Swift's cooperative executor, and off Dispatch's bounded global
            // pool: once every pool thread waits for a child, the readers those
            // waits depend on can never start.
            try await withCheckedThrowingContinuation { continuation in
                Thread.detachNewThread {
                    continuation.resume(with: Result {
                        try Self.runBlocking(invocation, state: state, onOutput: onOutput)
                    })
                }
            }
        } onCancel: {
            state.cancel()
        }
    }

    private static func validate(_ invocation: ProcessInvocation) throws {
        if let limit = invocation.outputByteLimit, limit <= 0 {
            throw ProcessRunnerError.invalidInvocation("output byte limit must be positive")
        }
        // Keep the existing bounded invocation contract. Large SVN selections
        // use targets files instead of unbounded argument arrays.
        guard invocation.arguments.count < 4_096 else {
            throw ProcessRunnerError.invalidInvocation("too many command arguments; use a targets file")
        }

        var fileIndices = Set<Int>()
        for file in invocation.argumentFiles {
            guard invocation.arguments.indices.contains(file.argumentIndex),
                  fileIndices.insert(file.argumentIndex).inserted else {
                throw ProcessRunnerError.invalidInvocation("invalid or duplicate argument file index")
            }
        }

        guard invocation.executableURL.isFileURL,
              invocation.executableURL.path.hasPrefix("/") else {
            throw ProcessRunnerError.invalidInvocation("executable must be an absolute file URL")
        }

        if let directory = invocation.currentDirectoryURL,
           (!directory.isFileURL || !directory.path.hasPrefix("/")) {
            throw ProcessRunnerError.invalidInvocation("working directory must be an absolute file URL")
        }

        guard invocation.arguments.allSatisfy({ !$0.contains("\0") }) else {
            throw ProcessRunnerError.invalidInvocation("arguments cannot contain NUL bytes")
        }

        guard invocation.environment.allSatisfy({ key, value in
            !key.isEmpty && !key.contains("=") && !key.contains("\0") && !value.contains("\0")
        }) else {
            throw ProcessRunnerError.invalidInvocation("environment contains an invalid key or value")
        }
    }

    private static func runBlocking(
        _ invocation: ProcessInvocation,
        state: RunningProcessState,
        onOutput: (@Sendable (ProcessOutputChunk) -> Void)?
    ) throws -> ProcessResult {
        if state.isCancelled {
            throw CancellationError()
        }

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        let inputPipe = invocation.standardInput == nil ? nil : Pipe()
        if let inputPipe,
           Darwin.fcntl(inputPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == -1 {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            throw ProcessRunnerError.launchFailed("Unable to configure standard input: \(error.localizedDescription)")
        }

        var temporaryDirectory: URL?
        defer {
            if let temporaryDirectory {
                try? FileManager.default.removeItem(at: temporaryDirectory)
            }
        }
        var arguments = invocation.arguments
        if !invocation.argumentFiles.isEmpty {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("SvnDock-process-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
                temporaryDirectory = directory
                for file in invocation.argumentFiles {
                    let url = directory.appendingPathComponent("input-\(file.argumentIndex)")
                    let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                    defer { try? handle.close() }
                    try handle.write(contentsOf: file.contents)
                    arguments[file.argumentIndex] = url.path
                }
            } catch {
                throw ProcessRunnerError.launchFailed(error.localizedDescription)
            }
        }

        let environment = (invocation.inheritsEnvironment ? ProcessInfo.processInfo.environment : [:]).merging(
            invocation.environment,
            uniquingKeysWith: { _, newValue in newValue }
        )
        let argumentBytes = arguments.reduce(invocation.executableURL.path.utf8.count + 1) {
            $0 + $1.utf8.count + 1
        }
        let environmentBytes = environment.reduce(0) {
            $0 + $1.key.utf8.count + $1.value.utf8.count + 2
        }
        let pointerBytes = (arguments.count + environment.count + 3) * MemoryLayout<UnsafeRawPointer>.size
        let byteLimit = sysconf(_SC_ARG_MAX)
        guard byteLimit <= 0 || argumentBytes + environmentBytes + pointerBytes < byteLimit else {
            throw ProcessRunnerError.invalidInvocation("command arguments and environment exceed the system size limit")
        }

        if state.isCancelled { throw CancellationError() }
        let pid = try spawn(invocation, arguments: arguments, environment: environment,
                            outputPipe: outputPipe, errorPipe: errorPipe, inputPipe: inputPipe)
        state.didLaunch(pid)
        // Only the child owns these ends now. Keeping a parent writer open
        // would prevent the corresponding reader from ever observing EOF.
        try? outputPipe.fileHandleForWriting.close()
        try? errorPipe.fileHandleForWriting.close()
        try? inputPipe?.fileHandleForReading.close()

        let output = LockedData()
        let errors = LockedData()
        let drains = DispatchGroup()
        let delivery = ProcessOutputDelivery(handler: onOutput)

        drains.enter()
        Thread.detachNewThread {
            readOutput(from: outputPipe.fileHandleForReading, stream: .standardOutput,
                       limit: invocation.outputByteLimit, retain: invocation.outputRetention.retains(.standardOutput), into: output, delivery: delivery)
            drains.leave()
        }

        drains.enter()
        Thread.detachNewThread {
            readOutput(from: errorPipe.fileHandleForReading, stream: .standardError,
                       limit: invocation.outputByteLimit, retain: invocation.outputRetention.retains(.standardError), into: errors, delivery: delivery)
            drains.leave()
        }

        if let inputPipe, let standardInput = invocation.standardInput, !standardInput.isEmpty {
            do {
                try writeStandardInput(standardInput, to: inputPipe.fileHandleForWriting)
            } catch {
                // A command is allowed to close stdin early; its exit status and
                // stderr are more useful than turning that into a launch error.
            }
        }
        try? inputPipe?.fileHandleForWriting.close()

        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            if errno == EINTR { continue }
            state.didExit(pid)
            state.clear(pid)
            throw ProcessRunnerError.launchFailed("Unable to wait for child process (errno \(errno))")
        }
        state.didExit(pid)
        drains.wait()
        state.clear(pid)

        if state.isCancelled {
            throw CancellationError()
        }

        if let code = output.readError ?? errors.readError {
            throw ProcessRunnerError.outputReadFailed(code)
        }

        if let limit = invocation.outputByteLimit, output.exceededLimit || errors.exceededLimit {
            throw ProcessRunnerError.outputLimitExceeded(limit)
        }

        let exitedNormally = status & 0x7f == 0
        return ProcessResult(
            terminationStatus: exitedNormally ? (status >> 8) & 0xff : status & 0x7f,
            terminationReason: exitedNormally ? .exit : .uncaughtSignal,
            standardOutput: output.value,
            standardError: errors.value
        )
    }

    private static func spawn(
        _ invocation: ProcessInvocation,
        arguments: [String],
        environment: [String: String],
        outputPipe: Pipe,
        errorPipe: Pipe,
        inputPipe: Pipe?
    ) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        func checked(_ code: Int32) throws {
            if code != 0 {
                throw ProcessRunnerError.launchFailed(POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription)
            }
        }
        try checked(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try checked(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try checked(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
            | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF)))
        try checked(posix_spawnattr_setpgroup(&attributes, 0))
        // GCD worker threads can block termination signals. A child must not
        // inherit that mask or ignored parent dispositions across exec.
        var signalMask = sigset_t()
        sigemptyset(&signalMask)
        try checked(posix_spawnattr_setsigmask(&attributes, &signalMask))
        var signalDefaults = sigset_t()
        sigfillset(&signalDefaults)
        sigdelset(&signalDefaults, SIGKILL)
        sigdelset(&signalDefaults, SIGSTOP)
        try checked(posix_spawnattr_setsigdefault(&attributes, &signalDefaults))
        if let directory = invocation.currentDirectoryURL {
            try checked(posix_spawn_file_actions_addchdir_np(&actions, directory.path))
        }
        try checked(posix_spawn_file_actions_adddup2(&actions, outputPipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO))
        try checked(posix_spawn_file_actions_adddup2(&actions, errorPipe.fileHandleForWriting.fileDescriptor, STDERR_FILENO))
        if let inputPipe {
            try checked(posix_spawn_file_actions_adddup2(&actions, inputPipe.fileHandleForReading.fileDescriptor, STDIN_FILENO))
        } else {
            try checked(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        }
        // strdup uses Swift's literal UTF-8 representation, unlike NSString's
        // filesystem representation used by Foundation.Process on macOS.
        var argv = ([invocation.executableURL.path] + arguments).map { strdup($0) } + [nil]
        var envp = environment.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let code = argv.withUnsafeMutableBufferPointer { argumentPointers in
            envp.withUnsafeMutableBufferPointer { environmentPointers in
                posix_spawn(&pid, invocation.executableURL.path, &actions, &attributes,
                            argumentPointers.baseAddress!, environmentPointers.baseAddress!)
            }
        }
        try checked(code)
        return pid
    }

    private static func readOutput(
        from handle: FileHandle,
        stream: ProcessOutputStream,
        limit: Int?,
        retain: Bool,
        into output: LockedData,
        delivery: ProcessOutputDelivery
    ) {
        var data = Data()
        var exceededLimit = false
        var allowedByteCount = 0
        var readError: Int32?
        var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
        while true {
            // read(2) returns the bytes currently available. FileHandle's
            // readData(ofLength:) can wait for a full buffer and delay small
            // progress notifications until the command exits.
            let count = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                readError = errno
                break
            }
            let chunk = Data(buffer.prefix(count))
            let remaining = limit.map { $0 - allowedByteCount } ?? count
            if count > remaining { exceededLimit = true }
            let allowed = chunk.prefix(remaining)
            if limit != nil { allowedByteCount += allowed.count }
            if retain { data.append(allowed) }
            if !allowed.isEmpty {
                delivery.deliver(ProcessOutputChunk(stream: stream, data: Data(allowed)))
            }
            // Continue draining both pipes even after exceeding the bound, so
            // a child writing stdout and stderr cannot block waiting for us.
        }
        output.set(data, exceededLimit: exceededLimit, readError: readError)
    }

    private static func writeStandardInput(_ data: Data, to handle: FileHandle) throws {
        // A child can close stdin before consuming it (including on cancel).
        // F_SETNOSIGPIPE on this private pipe converts that into EPIPE without
        // changing the app's signal handlers or other threads' signal masks.
        // Write directly so partial writes and interruptions remain explicit.
        try data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(handle.fileDescriptor, baseAddress.advanced(by: offset), bytes.count - offset)
                if written > 0 {
                    offset += written
                } else {
                    let error = written == 0 ? EIO : errno
                    if error == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
                }
            }
        }
    }
}

// The lock protects all mutable storage.
private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    private var limitExceeded = false
    private var storedReadError: Int32?

    var value: Data {
        lock.withLock { storage }
    }

    var exceededLimit: Bool {
        lock.withLock { limitExceeded }
    }

    var readError: Int32? { lock.withLock { storedReadError } }

    func set(_ data: Data, exceededLimit: Bool = false, readError: Int32? = nil) {
        lock.withLock {
            storage = data
            limitExceeded = exceededLimit
            storedReadError = readError
        }
    }
}

// The immutable Sendable handler is called under the lock.
private final class ProcessOutputDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private let handler: (@Sendable (ProcessOutputChunk) -> Void)?

    init(handler: (@Sendable (ProcessOutputChunk) -> Void)?) { self.handler = handler }

    func deliver(_ chunk: ProcessOutputChunk) {
        guard let handler else { return }
        lock.withLock { handler(chunk) }
    }
}

// The lock serializes access to all process state and signals.
private final class RunningProcessState: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t?
    private var cancelled = false
    private var leaderRunning = false
    private var terminationRequested = false
    private var processGroup: pid_t?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func didLaunch(_ pid: pid_t) {
        lock.withLock {
            self.pid = pid
            leaderRunning = true
            if pid > 0, Darwin.getpgid(pid) == pid, pid != Darwin.getpgrp() {
                processGroup = pid
            }
            if cancelled { terminateLocked() }
        }
    }

    func clear(_ pid: pid_t) {
        lock.withLock {
            guard self.pid == pid else { return }
            self.pid = nil
            processGroup = nil
        }
    }

    func didExit(_ pid: pid_t) {
        lock.withLock {
            guard self.pid == pid else { return }
            leaderRunning = false
            if cancelled { signalLocked(SIGKILL) }
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if pid != nil { terminateLocked() }
        }
    }

    private func terminateLocked() {
        guard !terminationRequested, let pid else { return }
        terminationRequested = true
        signalLocked(leaderRunning ? SIGTERM : SIGKILL)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                guard self.pid == pid else { return }
                self.signalLocked(SIGKILL)
            }
        }
    }

    private func signalLocked(_ signal: Int32) {
        if let processGroup {
            _ = Darwin.kill(-processGroup, signal)
        } else if let pid, leaderRunning {
            _ = Darwin.kill(pid, signal)
        }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
