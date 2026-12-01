import Foundation

public struct SVNExecutableVersion: Sendable, Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public var description: String { "\(major).\(minor).\(patch)" }

    static let minimum = Self(major: 1, minor: 10, patch: 0)

    init?(output: String) {
        let token = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let numbers = token.split(separator: "-", maxSplits: 1).first?.split(separator: ".")
        guard let numbers, numbers.count == 3,
              let major = Int(numbers[0]), let minor = Int(numbers[1]), let patch = Int(numbers[2]),
              major >= 0, minor >= 0, patch >= 0 else { return nil }
        self.init(major: major, minor: minor, patch: patch)
    }

    private init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

public struct SvnCredentials: Sendable {
    public let username: String
    let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

struct SvnInvocationResult: Sendable {
    let process: ProcessResult
    let id: UUID
    let finishedAt: ContinuousClock.Instant

    func parse<Value>(_ decode: (Data) throws -> Value) throws(SvnError) -> Value {
        do { return try decode(process.standardOutput) }
        catch { throw SvnError(kind: .other, detail: String(describing: error), invocationID: id) }
    }
}

/// The command boundary. Only this layer adds configuration, credentials,
/// deadlines and invocation logging to command-builder output.
public struct SvnClient: Sendable {
    public let executableURL: URL
    private let configDirectory: URL?
    private let log: any SvnLog
    private let networkTimeout: Duration
    private let runner: any ProcessRunning
    private let disablePasswordStores: Bool
    let session: SessionCredentialStore

    public init(executableURL: URL, configDirectory: URL? = nil, log: any SvnLog,
                networkTimeout: Duration = .seconds(60), runner: any ProcessRunning = ProcessRunner()) {
        self.init(executableURL: executableURL, configDirectory: configDirectory, log: log,
                  networkTimeout: networkTimeout, runner: runner, session: SessionCredentialStore())
    }

    private init(executableURL: URL, configDirectory: URL?, log: any SvnLog, networkTimeout: Duration,
                 runner: any ProcessRunning, session: SessionCredentialStore) {
        let testing = ProcessInfo.processInfo.environment["SVNDOCK_TESTING"] == "1"
            || NSClassFromString("XCTestCase") != nil
            || CommandLine.arguments.contains { $0.hasSuffix(".xctest") }
        precondition(!testing || configDirectory != nil, "Tests must inject a private SVN configuration")
        self.executableURL = executableURL
        self.configDirectory = configDirectory
        self.log = log
        self.networkTimeout = networkTimeout
        self.runner = runner
        self.session = session
        disablePasswordStores = testing
    }

    public static func detect(
        locator: SVNExecutableLocator = .init(), environment: [String: String] = ProcessInfo.processInfo.environment,
        configDirectory: URL? = nil, log: any SvnLog, directory: URL? = nil,
        executableOverride: String = "", networkTimeout: Duration = .seconds(60), retainingCredentialsFrom previous: Self? = nil
    ) async throws(SvnError) -> Self {
        let executable: URL
        do {
            if executableOverride.isEmpty {
                executable = try locator.locate(environment: environment)
            } else {
                guard executableOverride.hasPrefix("/"), !executableOverride.contains("\0") else {
                    throw SVNExecutableNotFoundError(attemptedPaths: [])
                }
                let explicit = SVNExecutableLocator(candidatePaths: [])
                executable = try explicit.locate(environment: [explicit.environmentOverrideKey: executableOverride])
            }
        }
        catch { throw SvnError(kind: .executableMissing, detail: String(describing: error)) }
        let session = previous.flatMap { $0.configDirectory == configDirectory ? $0.session : nil } ?? SessionCredentialStore()
        let client = Self(executableURL: executable, configDirectory: configDirectory, log: log,
                          networkTimeout: networkTimeout, runner: ProcessRunner(), session: session)
        _ = try await client.version(in: directory)
        return client
    }

    public func version(in directory: URL? = nil) async throws(SvnError) -> SVNExecutableVersion {
        let result = try await execute(.init(executableURL: executableURL, arguments: ["--version", "--quiet"],
                                             currentDirectoryURL: directory ?? configDirectory?.deletingLastPathComponent()))
        let output = result.process.standardOutputString
        guard let version = SVNExecutableVersion(output: output), version >= .minimum else {
            throw SvnError(kind: .unsupportedVersion, detail: output, invocationID: result.id)
        }
        return version
    }

    public func info(in workingCopy: WorkingCopy) async throws(SvnError) -> SVNInfo {
        let result = try await run(.info, in: workingCopy)
        return try result.parse(SVNXMLParser.parseInfo)
    }

    public func workingCopyRoot(at directory: URL) async throws(SvnError) -> URL {
        guard directory.isFileURL else { throw SvnError(kind: .notAWorkingCopy) }
        let selected = directory.resolvingSymlinksInPath().standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: selected.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SvnError(kind: .notAWorkingCopy)
        }
        var candidate = selected
        while true {
            do throws(SvnError) {
                let info = try await info(in: WorkingCopy(localPath: candidate))
                guard info.kind == .directory, let reported = info.workingCopyRootURL, info.repositoryUUID != nil else {
                    throw SvnError(kind: .notAWorkingCopy)
                }
                let root = reported.resolvingSymlinksInPath().standardizedFileURL
                guard SVNPath.contains(selected.path, under: root.path) else { throw SvnError(kind: .notAWorkingCopy) }
                return root
            } catch {
                guard error.kind == .pathNotFound || error.kind == .notAWorkingCopy || error.codes.contains(200009) else {
                    throw error
                }
                var parent = candidate.deletingLastPathComponent()
                while parent.path != "/", !FileManager.default.fileExists(atPath: parent.appendingPathComponent(".svn").path) {
                    parent = parent.deletingLastPathComponent()
                }
                guard parent.path != "/", parent.path != candidate.path else { throw SvnError(kind: .notAWorkingCopy) }
                candidate = parent
            }
        }
    }

    public func repositoryInfo(at url: URL, revision: RevisionSpec = .head, directory: URL? = nil, credentials: SvnCredentials? = nil,
                               remember: Bool = false) async throws(SvnError) -> SVNInfo {
        let target = try Self.repositoryArgument(url, at: revision)
        let result = try await execute(invocation(["info", "--xml", "--", target], directory: directory),
                                       network: !url.isFileURL, credentials: credentials, remember: remember)
        return try result.parse(SVNXMLParser.parseInfo)
    }

    public func interactiveRepositoryInfo(at repository: URL) throws(SvnError) -> [String] {
        let target = try Self.repositoryArgument(repository, at: .head)
        let configuration = configDirectory.map { ["--config-dir", $0.path] } ?? []
        return [executableURL.path, "info"] + configuration + ["--", target]
    }

    func run(_ operation: SVNOperationKind, in copy: WorkingCopy, paths: [RelativePath] = [],
             network: Bool = false, credentials: SvnCredentials? = nil, username: String? = nil,
             onOutput: (@Sendable (ProcessOutputChunk) -> Void)? = nil) async throws(SvnError) -> SvnInvocationResult {
        let invocation: ProcessInvocation
        do { invocation = try SVNCommandBuilder(executableURL: executableURL).makeInvocation(for: operation, in: copy) }
        catch { throw SvnError(kind: .other, paths: paths, detail: String(describing: error)) }
        return try await execute(invocation, workingCopyID: copy.id, paths: paths, network: network,
                                 credentials: credentials, username: username, onOutput: onOutput)
    }

    func invocation(_ arguments: [String], directory: URL?, input: Data? = nil,
                    files: [ProcessArgumentFile] = [], retaining: ProcessOutputRetention = .all) -> ProcessInvocation {
        .init(executableURL: executableURL, arguments: arguments, currentDirectoryURL: directory,
              environment: ["LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8"], standardInput: input, argumentFiles: files,
              outputRetention: retaining)
    }

    static func repositoryArgument(_ url: URL, at revision: SVNRevision) throws(SvnError) -> String {
        do {
            let validated = try SVNCheckout.repositoryURL(from: url.absoluteString)
            if case let .number(value) = revision, value < 0 {
                throw SVNCommandBuilderError.invalidRevision(value)
            }
            return validated.absoluteString + "@" + revision.commandLineValue
        } catch {
            throw SvnError(kind: .other, detail: String(describing: error))
        }
    }

    func execute(
        _ invocation: ProcessInvocation, workingCopyID: UUID? = nil, paths: [RelativePath] = [],
        network: Bool = false, credentials: SvnCredentials? = nil, remember: Bool = false, username: String? = nil,
        onOutput: (@Sendable (ProcessOutputChunk) -> Void)? = nil
    ) async throws(SvnError) -> SvnInvocationResult {
        let configured = try configure(invocation, credentials: credentials, remember: remember, username: username)
        let id = UUID()
        let startedAt = Date()
        let clock = ContinuousClock()
        let start = clock.now
        let command = invocation.arguments.first == "--version" ? "version" : invocation.arguments.first ?? ""
        let arguments = logArguments(configured, paths: paths, secret: credentials?.password)
        var process: ProcessResult?
        var failure: SvnError?
        do {
            let result = try await runProcess(configured, network: network, onOutput: onOutput)
            process = result
            if !result.succeeded {
                let codes = SvnError.errorCodes(in: result.standardErrorString)
                failure = SvnError(kind: SvnError.classify(codes, suppliedCredentials: credentials != nil), codes: codes,
                                   paths: paths, detail: SvnRedaction.clean(result.standardErrorString, secret: credentials?.password),
                                   invocationID: id, interrupted: result.terminationReason == .uncaughtSignal)
            }
        } catch {
            let kind: SvnError.Kind
            switch error {
            case is CancellationError: kind = .cancelled
            case is NetworkDeadline: kind = .timeout
            default: kind = .other
            }
            failure = SvnError(kind: kind, paths: paths,
                               detail: SvnRedaction.clean(String(describing: error), secret: credentials?.password),
                               invocationID: id, interrupted: kind == .cancelled || kind == .timeout)
        }
        let finishedAt = clock.now
        let elapsed = start.duration(to: finishedAt).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        // File bodies and patches are not diagnostics. Some read commands
        // already stream or suppress stdout, so only collect metadata commands.
        let diagnosticCommands = ["version", "info", "status", "update", "commit", "cleanup"]
        let output = diagnosticCommands.contains(command) ? process?.standardOutput : nil
        await log.record(.init(id: id, workingCopyID: workingCopyID, command: command, arguments: arguments,
                               startedAt: startedAt, duration: seconds, exitCode: process?.terminationStatus,
                               codes: failure?.codes ?? [], kind: failure?.kind, activityID: SvnActivityScope.id,
                               standardOutputTail: Self.outputTail(output, secret: credentials?.password),
                               standardErrorTail: Self.outputTail(process?.standardError, secret: credentials?.password)
                                   ?? failure.flatMap { Self.outputTail(Data($0.detail.utf8), secret: credentials?.password) }))
        if let failure { throw failure }
        guard let process else { throw SvnError(kind: .other, paths: paths, invocationID: id) }
        return .init(process: process, id: id, finishedAt: finishedAt)
    }

    private static func outputTail(_ bytes: Data?, secret: String?) -> String? {
        guard let bytes, !bytes.isEmpty else { return nil }
        var tail = bytes.suffix(1_024)
        if tail.count < bytes.count {
            // Do not expose the unlabelled end of a truncated URL or diagnostic.
            guard let newline = tail.firstIndex(of: 0x0A) else { return nil }
            tail = tail[tail.index(after: newline)...]
        }
        let string = SvnRedaction.clean(String(decoding: tail, as: UTF8.self), secret: secret)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return string.isEmpty ? nil : string
    }

    private func configure(_ invocation: ProcessInvocation, credentials: SvnCredentials?,
                           remember: Bool, username: String?) throws(SvnError) -> ProcessInvocation {
        var flags: [String] = []
        var input = invocation.standardInput
        if !invocation.arguments.contains("--non-interactive") { flags.append("--non-interactive") }
        if let configDirectory { flags += ["--config-dir", configDirectory.path] }
        if disablePasswordStores {
            flags += ["--config-option", "config:auth:password-stores=", "--no-auth-cache"]
        }
        let breaks = CharacterSet(charactersIn: "\r\n\0")
        if let username = credentials?.username ?? username {
            guard !username.isEmpty, username.rangeOfCharacter(from: breaks) == nil else {
                throw SvnError(kind: .other, detail: "invalid SVN username")
            }
            flags += ["--username", username]
        }
        if let credentials {
            guard input == nil, credentials.password.rangeOfCharacter(from: breaks) == nil else {
                throw SvnError(kind: .other, detail: "invalid SVN credential input")
            }
            flags.append("--password-from-stdin")
            if !disablePasswordStores {
                if remember {
                    flags += ["--config-option", "config:auth:password-stores=keychain",
                              "--config-option", "servers:global:store-plaintext-passwords=no"]
                } else {
                    flags.append("--no-auth-cache")
                }
            }
            input = Data((credentials.password + "\n").utf8)
        }
        var arguments = invocation.arguments
        let insertionIndex = min(1, arguments.count)
        arguments.insert(contentsOf: flags, at: insertionIndex)
        let files = invocation.argumentFiles.map { file in
            ProcessArgumentFile(argumentIndex: file.argumentIndex + (file.argumentIndex < insertionIndex ? 0 : flags.count),
                                contents: file.contents)
        }
        return .init(executableURL: invocation.executableURL, arguments: arguments,
                     currentDirectoryURL: invocation.currentDirectoryURL, environment: invocation.environment,
                     standardInput: input, argumentFiles: files, outputByteLimit: invocation.outputByteLimit,
                     outputRetention: invocation.outputRetention, inheritsEnvironment: invocation.inheritsEnvironment)
    }

    private func logArguments(_ invocation: ProcessInvocation, paths: [RelativePath], secret: String?) -> [String] {
        let pathsAreSummarized = paths.count > 5
        let arguments = pathsAreSummarized ? Array(invocation.arguments.prefix { $0 != "--" }) : invocation.arguments
        let inputFiles = Set(invocation.argumentFiles.map(\.argumentIndex))
        var result = arguments.enumerated().dropFirst().map { index, argument in
            if arguments[index - 1] == "--username" { return "<credential>" }
            if inputFiles.contains(index) { return "<private file>" }
            return SvnRedaction.clean(argument, secret: secret)
        }
        if let pathsInFile = invocation.arguments.firstIndex(of: "--targets"), !pathsAreSummarized,
           inputFiles.contains(pathsInFile + 1) {
            result.append(contentsOf: paths.map { SvnRedaction.clean($0.value, secret: secret) })
        }
        if pathsAreSummarized { result.append("<\(paths.count) paths>") }
        return result
    }

    private struct NetworkDeadline: Error {}

    private func runProcess(_ invocation: ProcessInvocation, network: Bool,
                            onOutput: (@Sendable (ProcessOutputChunk) -> Void)?) async throws -> ProcessResult {
        let run: @Sendable () async throws -> ProcessResult = {
            if let onOutput { return try await runner.run(invocation, onOutput: onOutput) }
            return try await runner.run(invocation)
        }
        guard network else { return try await run() }
        return try await withThrowingTaskGroup(of: ProcessResult.self) { group in
            group.addTask(operation: run)
            group.addTask {
                try await Task.sleep(for: networkTimeout)
                throw NetworkDeadline()
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }
}
