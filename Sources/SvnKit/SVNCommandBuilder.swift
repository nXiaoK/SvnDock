import Foundation

public enum SVNCommandBuilderError: Error, LocalizedError, Equatable, Sendable {
    case executableIsNotAbsoluteFileURL
    case workingCopyIsNotAbsoluteFileURL
    case operationWorkingCopyMismatch
    case invalidArgument(String)
    case pathOutsideWorkingCopy(String)
    case pathsRequired(String)
    case emptyCommitMessage
    case invalidRevision(Int)
    case invalidLogLimit(Int)
    case invalidIgnorePattern(String)

    public var errorDescription: String? {
        switch self {
        case .executableIsNotAbsoluteFileURL:
            return "The SVN executable must be an absolute file URL."
        case .workingCopyIsNotAbsoluteFileURL:
            return "The working copy must be an absolute file URL."
        case .operationWorkingCopyMismatch:
            return "The operation belongs to a different working copy."
        case let .invalidArgument(argument):
            return "An SVN argument is invalid: \(argument)"
        case let .pathOutsideWorkingCopy(path):
            return "The selected path is outside the working copy: \(path)"
        case let .pathsRequired(command):
            return "At least one path is required for svn \(command)."
        case .emptyCommitMessage:
            return "A non-empty commit message is required."
        case let .invalidRevision(revision):
            return "SVN revision must not be negative: \(revision)"
        case let .invalidLogLimit(limit):
            return "SVN log limit must be between 1 and 10,000: \(limit)"
        case let .invalidIgnorePattern(pattern):
            return "An svn:ignore pattern is invalid: \(pattern)"
        }
    }
}

/// Builds an argv array for SVN. It never constructs a shell command string.
///
/// Every selected path is normalized, checked to be within the working copy,
/// and passed after `--` or through a targets file to prevent a filename
/// beginning with `-` from being interpreted as an option.
public struct SVNCommandBuilder: Sendable {
    public let executableURL: URL
    public var nonInteractive: Bool

    public init(executableURL: URL, nonInteractive: Bool = true) throws {
        guard executableURL.isFileURL, executableURL.path.hasPrefix("/") else {
            throw SVNCommandBuilderError.executableIsNotAbsoluteFileURL
        }
        self.executableURL = executableURL.standardizedFileURL
        self.nonInteractive = nonInteractive
    }

    public func makeInvocation(
        for operation: SVNOperation,
        in workingCopy: WorkingCopy,
        outputByteLimit: Int? = nil,
        outputRetention: ProcessOutputRetention = .all
    ) throws -> ProcessInvocation {
        guard operation.workingCopyID == workingCopy.id else {
            throw SVNCommandBuilderError.operationWorkingCopyMismatch
        }
        return try makeInvocation(for: operation.kind, in: workingCopy,
                                  outputByteLimit: outputByteLimit, outputRetention: outputRetention)
    }

    public func makeInvocation(
        for operation: SVNOperationKind,
        in workingCopy: WorkingCopy,
        outputByteLimit: Int? = nil,
        outputRetention: ProcessOutputRetention = .all
    ) throws -> ProcessInvocation {
        let root = workingCopy.localPath.standardizedFileURL
        guard root.isFileURL, root.path.hasPrefix("/") else {
            throw SVNCommandBuilderError.workingCopyIsNotAbsoluteFileURL
        }

        var arguments: [String]
        var standardInput: Data? = nil
        var argumentFiles: [ProcessArgumentFile] = []

        switch operation {
        case let .status(options):
            // Normal change lists remain sparse. Finder opts into normal nodes
            // only for explicitly bounded directory listings.
            arguments = ["status", "--xml"]
            if options.includeUnchanged { arguments.append("--verbose") }
            if options.ignoreExternals { arguments.append("--ignore-externals") }
            if options.showRemoteUpdates {
                arguments.append("--show-updates")
            }
            if options.includeIgnored {
                arguments.append("--no-ignore")
            }
            if let depth = options.depth {
                arguments.append(contentsOf: ["--depth", depth.rawValue])
            }
            appendCommonOptions(to: &arguments)
            arguments.append("--")
            arguments.append(contentsOf: try safePaths(
                options.paths,
                root: root,
                emptyMeansRoot: true,
                escapePegRevision: true
            ))

        case let .historicalInfo(url, pegRevision, revision):
            guard revision >= 0, pegRevision >= revision else {
                throw SVNCommandBuilderError.invalidRevision(revision)
            }
            arguments = ["info", "--xml", "--revision", String(revision)]
            appendCommonOptions(to: &arguments)
            arguments.append(contentsOf: ["--", try repositoryTarget(url, revision: pegRevision)])

        case let .restoreFile(path, sourceURL, sourceRevision, targetURL, targetRevision):
            guard targetRevision >= 0, sourceRevision >= targetRevision else {
                throw SVNCommandBuilderError.invalidRevision(targetRevision)
            }
            // Two explicit sources keep the third argument a literal local
            // target, including @ filenames. --ignore-ancestry prevents merge
            // tracking from skipping changes or adding svn:mergeinfo.
            arguments = ["merge", "--ignore-ancestry", "--accept", "postpone", "--depth", "empty"]
            appendCommonOptions(to: &arguments)
            arguments.append(contentsOf: ["--",
                try repositoryTarget(sourceURL, revision: sourceRevision),
                try repositoryTarget(targetURL, revision: targetRevision)])
            arguments.append(contentsOf: try requiredSafePaths([path], root: root,
                command: "restore file", escapePegRevision: false))

        case .info:
            arguments = ["info", "--xml"]
            appendCommonOptions(to: &arguments)
            arguments.append(contentsOf: ["--", "."])

        case let .infoTargets(paths, depth):
            arguments = ["info", "--xml", "--depth", depth.rawValue]
            appendCommonOptions(to: &arguments)
            appendFileTargets(
                try requiredSafePaths(paths, root: root, command: "info", escapePegRevision: true),
                to: &arguments,
                files: &argumentFiles
            )

        case let .update(revision):
            arguments = ["update"]
            if let revision {
                if case let .number(value) = revision, value < 0 {
                    throw SVNCommandBuilderError.invalidRevision(value)
                }
                arguments.append(contentsOf: ["--revision", revision.commandLineValue])
            }
            appendCommonOptions(to: &arguments)
            arguments.append(contentsOf: ["--", "."])

        case let .commit(paths, message, keepLocks, depth):
            let normalizedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalizedMessage.isEmpty else {
                throw SVNCommandBuilderError.emptyCommitMessage
            }
            try validate(argument: normalizedMessage)
            // Preserve stdin for password authentication. ProcessRunner owns
            // the private log-message file and removes it after the command.
            arguments = ["commit", "--file", "", "--encoding", "UTF-8"]
            argumentFiles.append(.init(argumentIndex: 2, contents: Data(normalizedMessage.utf8)))
            if let depth { arguments.append(contentsOf: ["--depth", depth.rawValue]) }
            if keepLocks {
                arguments.append("--no-unlock")
            }
            appendCommonOptions(to: &arguments)
            let targets = try safePaths(
                paths,
                root: root,
                emptyMeansRoot: true,
                escapePegRevision: true
            )
            // A single commit must remain one transaction even for tens of
            // thousands of paths. A targets file avoids both Foundation's
            // argument-count limit and the OS argument-byte limit.
            // Targets that SVN splits or trims in a targets file stay literal
            // argv entries after the option terminator.
            appendFileTargets(targets, to: &arguments, files: &argumentFiles)

        case let .add(paths, parents, force, depth):
            arguments = ["add"]
            if force {
                arguments.append("--force")
            }
            if parents {
                arguments.append("--parents")
            }
            if let depth {
                arguments.append(contentsOf: ["--depth", depth.rawValue])
            }
            appendCommonOptions(to: &arguments)
            let targets = try requiredSafePaths(
                paths,
                root: root,
                command: "add",
                escapePegRevision: true
            )
            // Keep small additions directly readable in argv while avoiding
            // process argument limits for large selections or long UTF-8 paths.
            appendTargets(targets, to: &arguments, files: &argumentFiles)

        case let .delete(paths):
            // Only schedule local working-copy deletion. Keeping disk content
            // protects a file recreated after the missing-file preflight.
            arguments = ["delete", "--keep-local"]
            appendCommonOptions(to: &arguments)
            appendFileTargets(
                try requiredSafePaths(paths, root: root, command: "delete", escapePegRevision: true),
                to: &arguments,
                files: &argumentFiles
            )

        case let .revert(paths, depth):
            arguments = ["revert", "--depth", depth.rawValue]
            appendCommonOptions(to: &arguments)
            let targets = try requiredSafePaths(
                paths,
                root: root,
                command: "revert",
                escapePegRevision: true
            )
            appendTargets(targets, to: &arguments, files: &argumentFiles)

        case .cleanup:
            arguments = ["cleanup"]
            appendCommonOptions(to: &arguments)
            arguments.append(contentsOf: ["--", "."])

        case .upgrade:
            arguments = ["upgrade"]
            appendCommonOptions(to: &arguments)
            arguments.append(contentsOf: ["--", "."])

        case let .diff(paths, depth):
            // Side-by-side presentation relies on Subversion's unified diff
            // grammar, regardless of any external diff command in user config.
            arguments = ["diff", "--internal-diff", "-x", "-u"]
            if let depth {
                arguments.append(contentsOf: ["--depth", depth.rawValue])
            }
            appendCommonOptions(to: &arguments)
            arguments.append("--")
            // `svn diff` treats a local trailing `@` as part of the filename,
            // unlike commands such as add/commit/revert. Keep local paths raw.
            arguments.append(contentsOf: try safePaths(
                paths,
                root: root,
                emptyMeansRoot: true,
                escapePegRevision: false
            ))

        case let .classifiedDiff(paths, ignoringWhitespace):
            arguments = ["diff", "--internal-diff", "-x",
                         ignoringWhitespace ? "-u --ignore-eol-style -w" : "-u --ignore-eol-style",
                         "--depth", "empty"]
            appendCommonOptions(to: &arguments)
            arguments.append("--")
            arguments.append(contentsOf: try requiredSafePaths(
                paths, root: root, command: "diff", escapePegRevision: false
            ))

        case let .revisionLog(repositoryRoot, revision):
            try validateHistoryRevision(revision)
            arguments = ["log", "--xml", "--verbose", "--revision", String(revision), "--limit", "1"]
            appendCommonOptions(to: &arguments)
            arguments.append(contentsOf: ["--", try repositoryTarget(repositoryRoot, revision: revision)])

        case let .revisionSummary(repositoryRoot, revision):
            try validateHistoryRevision(revision)
            arguments = try revisionSummaryArguments(repositoryRoot, older: revision - 1, newer: revision)

        case let .revisionRangeSummary(repositoryRoot, older, newer):
            try validateHistoryRevision(older)
            guard older < newer else { throw SVNCommandBuilderError.invalidRevision(newer) }
            arguments = try revisionSummaryArguments(repositoryRoot, older: older, newer: newer)

        case let .revisionCopyDeletionSummary(repositoryRoot, revision, change):
            try validateHistoryRevision(revision)
            guard change.kind == .directory, change.deletesCopySource,
                  let sourcePath = change.copyFromPath, let sourceRevision = change.copyFromRevision else {
                throw SVNCommandBuilderError.invalidArgument("A copied directory deletion is required")
            }
            guard sourceRevision >= 0, sourceRevision < revision else {
                throw SVNCommandBuilderError.invalidRevision(sourceRevision)
            }
            let source = try SVNRepositoryPath.validate(sourcePath)
            arguments = ["diff", "--summarize", "--xml", "--depth", "infinity",
                         "--old", try repositoryTarget(repositoryRoot, revision: sourceRevision),
                         "--new", try repositoryTarget(repositoryRoot, revision: 0)]
            appendCommonOptions(to: &arguments)
            arguments.append(contentsOf: ["--", source])

        case let .revisionDiff(repositoryRoot, revision, change):
            try validateHistoryRevision(revision)
            let path = try SVNRepositoryPath.validate(change.path)
            arguments = ["diff", "--internal-diff", "-x", "-u", "--depth", "empty"]
            if change.comparesCopySource || change.deletesCopySource,
               let sourcePath = change.copyFromPath, let sourceRevision = change.copyFromRevision {
                guard sourceRevision >= 0, sourceRevision < revision else {
                    throw SVNCommandBuilderError.invalidRevision(sourceRevision)
                }
                let source = try SVNRepositoryPath.validate(sourcePath)
                if change.deletesCopySource {
                    // The copied destination never existed in either N-1 or N.
                    // Compare the actual source with the empty repository at r0
                    // so SVN can show its complete deletion without resolving a
                    // nonexistent destination peg URL.
                    arguments.append(contentsOf: [
                        "--old", try repositoryTarget(repositoryRoot, revision: sourceRevision),
                        "--new", try repositoryTarget(repositoryRoot, revision: 0)
                    ])
                    appendCommonOptions(to: &arguments)
                    arguments.append(contentsOf: ["--", source])
                } else {
                    arguments.append(contentsOf: [
                        "--old", try repositoryTarget(repositoryRoot.appendingPathComponent(source), revision: sourceRevision),
                        "--new", try repositoryTarget(repositoryRoot.appendingPathComponent(path), revision: revision)
                    ])
                    appendCommonOptions(to: &arguments)
                }
            } else {
                // Anchoring both sides at repository roots also supports nodes
                // missing on either side and paths that disappeared after N.
                arguments.append(contentsOf: [
                    "--notice-ancestry", "--show-copies-as-adds",
                    "--old", try repositoryTarget(repositoryRoot, revision: revision - 1),
                    "--new", try repositoryTarget(repositoryRoot, revision: revision)
                ])
                appendCommonOptions(to: &arguments)
                arguments.append(contentsOf: ["--", path])
            }

        case let .log(paths, limit, beforeRevision, startAtBase, search, startingRevision, requestedEarliest, target,
                      repositoryURL, pegRevision):
            guard (1...10_000).contains(limit) else {
                throw SVNCommandBuilderError.invalidLogLimit(limit)
            }
            let earliestRevision = requestedEarliest ?? 1
            try validateHistoryRevision(earliestRevision)
            let revisionRange: String
            if let beforeRevision {
                guard beforeRevision >= 0 else {
                    throw SVNCommandBuilderError.invalidRevision(beforeRevision)
                }
                guard beforeRevision > earliestRevision else {
                    throw SVNCommandBuilderError.invalidArgument("log cursor has no earlier revisions")
                }
                // The exclusive cursor is reduced only after validation; even
                // Int.min cannot overflow, and Int.max remains safe.
                revisionRange = "\(beforeRevision - 1):\(earliestRevision)"
            } else if let startingRevision {
                guard startingRevision >= earliestRevision else {
                    throw SVNCommandBuilderError.invalidRevision(startingRevision)
                }
                revisionRange = "\(startingRevision):\(earliestRevision)"
            } else if let target, case .number(let pin) = target.revision {
                try validateHistoryRevision(pin)
                revisionRange = "\(pin):\(earliestRevision)"
            } else if let pegRevision {
                try validateHistoryRevision(pegRevision)
                revisionRange = "\(pegRevision):\(earliestRevision)"
            } else {
                revisionRange = "\(startAtBase == true ? "BASE" : "HEAD"):\(earliestRevision)"
            }
            // For a working-copy path, Subversion otherwise defaults to
            // BASE:1 and hides commits newer than the local checkout.
            // Keep local peg identity for older pages so copies and moves keep
            // following the selected node's ancestry rather than a URL at HEAD.
            arguments = [
                "log", "--xml", "--revision", revisionRange,
                "--limit", String(limit)
            ]
            if let search, !search.isEmpty {
                try validate(argument: search)
                arguments.append(contentsOf: ["--verbose", "--search", search])
            }
            appendCommonOptions(to: &arguments)
            arguments.append("--")
            if let target {
                guard case .number(let pin) = target.revision else {
                    throw SVNCommandBuilderError.invalidArgument("repository history requires a numeric peg revision")
                }
                try validateHistoryRevision(pin)
                arguments.append(try repositoryTarget(target.url, revision: pin))
            } else if let repositoryURL {
                let relativePaths = try SVNCheckout.validatedChildNames(paths)
                guard !relativePaths.isEmpty else {
                    throw SVNCommandBuilderError.invalidArgument("repository log requires at least one relative path")
                }
                if let pegRevision {
                    try validateHistoryRevision(pegRevision)
                    arguments.append(try repositoryTarget(repositoryURL, revision: pegRevision))
                } else {
                    arguments.append(try repositoryHeadTarget(repositoryURL))
                }
                arguments.append(contentsOf: relativePaths)
            } else {
                arguments.append(contentsOf: try safePaths(
                    paths, root: root, emptyMeansRoot: true, escapePegRevision: true
                ))
            }

        case let .resolve(paths, accept):
            arguments = ["resolve", "--accept", accept.rawValue, "--depth", "empty"]
            appendCommonOptions(to: &arguments)
            appendTargets(try requiredSafePaths(
                paths, root: root, command: "resolve", escapePegRevision: true
            ), to: &arguments, files: &argumentFiles)

        case let .markResolvedWorking(path):
            arguments = ["resolved", "--depth", "empty"]
            appendCommonOptions(to: &arguments)
            arguments.append("--")
            arguments.append(contentsOf: try requiredSafePaths(
                [path], root: root, command: "resolved", escapePegRevision: true))

        case let .properties(paths):
            arguments = ["proplist", "--xml", "--verbose"]
            appendCommonOptions(to: &arguments)
            arguments.append("--")
            arguments.append(contentsOf: try safePaths(
                paths,
                root: root,
                emptyMeansRoot: true,
                escapePegRevision: true
            ))

        case let .setIgnore(path, patterns, property):
            for pattern in patterns {
                guard !pattern.isEmpty, !pattern.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 }) else {
                    throw SVNCommandBuilderError.invalidIgnorePattern(pattern)
                }
            }
            let command = patterns.isEmpty ? "propdel" : "propset"
            arguments = [command, property.rawValue]
            if !patterns.isEmpty {
                arguments += ["--file", "/dev/stdin", "--encoding", "UTF-8"]
                standardInput = Data((patterns.joined(separator: "\n") + "\n").utf8)
            }
            appendCommonOptions(to: &arguments)
            arguments.append("--")
            arguments.append(contentsOf: try requiredSafePaths(
                [path],
                root: root,
                command: "\(command) \(property.rawValue)",
                escapePegRevision: true
            ))
        }

        return ProcessInvocation(
            executableURL: executableURL,
            arguments: arguments,
            currentDirectoryURL: root,
            // Keep diagnostics in English without forcing ASCII filenames or
            // commit messages. macOS ships the en_US.UTF-8 locale.
            environment: ["LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8"],
            standardInput: standardInput,
            argumentFiles: argumentFiles,
            outputByteLimit: outputByteLimit,
            outputRetention: outputRetention
        )
    }

    private func appendCommonOptions(to arguments: inout [String]) {
        if nonInteractive {
            arguments.append("--non-interactive")
        }
    }

    private func validateHistoryRevision(_ revision: Int) throws {
        guard revision > 0 else { throw SVNCommandBuilderError.invalidRevision(revision) }
    }

    private func revisionSummaryArguments(_ root: URL, older: Int, newer: Int) throws -> [String] {
        var arguments = ["diff", "--summarize", "--xml", "--notice-ancestry",
                         "--old", try repositoryTarget(root, revision: older),
                         "--new", try repositoryTarget(root, revision: newer)]
        appendCommonOptions(to: &arguments)
        return arguments
    }

    private func repositoryTarget(_ url: URL, revision: Int) throws -> String {
        guard let scheme = url.scheme, ["file", "http", "https", "svn", "svn+ssh"].contains(scheme),
              url.query == nil, url.fragment == nil,
              !url.absoluteString.contains("\0") else {
            throw SVNCommandBuilderError.invalidArgument("Invalid SVN repository URL")
        }
        return url.absoluteString + "@" + String(revision)
    }

    private func repositoryHeadTarget(_ url: URL) throws -> String {
        guard let scheme = url.scheme, ["file", "http", "https", "svn", "svn+ssh"].contains(scheme),
              url.query == nil, url.fragment == nil,
              !url.absoluteString.contains("\0") else {
            throw SVNCommandBuilderError.invalidArgument("Invalid SVN repository URL")
        }
        return url.absoluteString + "@HEAD"
    }

    private func appendTargets(_ targets: [String], to arguments: inout [String], files: inout [ProcessArgumentFile]) {
        if targets.count > 1_000 || targets.reduce(0, { $0 + $1.utf8.count + 1 }) > 64_000 {
            appendFileTargets(targets, to: &arguments, files: &files)
        } else {
            arguments.append("--")
            arguments.append(contentsOf: targets)
        }
    }

    private func appendFileTargets(
        _ targets: [String],
        to arguments: inout [String],
        files: inout [ProcessArgumentFile]
    ) {
        var contents = Data()
        var literalTargets: [String] = []
        for target in targets {
            // SVN splits on CR/LF and trims ASCII whitespace from each line.
            // The ./ prefix protects leading whitespace, but trailing space,
            // tab, vertical tab and form feed must survive as literal argv.
            // An existing empty peg suffix (@) already protects its filename.
            if target.contains("\n") || target.contains("\r")
                || target.utf8.last.map({ $0 == 0x20 || (0x09...0x0d).contains($0) }) == true {
                literalTargets.append(target)
            } else {
                contents.append(contentsOf: [0x2e, 0x2f]) // ./
                contents.append(contentsOf: target.utf8)
                contents.append(0x0a)
            }
        }
        if !contents.isEmpty {
            arguments.append("--targets")
            files.append(ProcessArgumentFile(
                argumentIndex: arguments.count,
                contents: contents
            ))
            arguments.append("") // Replaced with a private file path by ProcessRunner.
        }
        arguments.append("--")
        arguments.append(contentsOf: literalTargets)
    }

    /// Returns working-copy-relative paths, accepting the root's physical
    /// spelling too (for example /tmp and /private/tmp), without peg escaping.
    public func normalizedLocalPaths(
        _ paths: [String], in workingCopy: WorkingCopy, command: String = "revert"
    ) throws -> [String] {
        try requiredSafePaths(
            paths,
            root: workingCopy.localPath.standardizedFileURL,
            command: command,
            escapePegRevision: false
        )
    }

    private func requiredSafePaths(
        _ paths: [String],
        root: URL,
        command: String,
        escapePegRevision: Bool
    ) throws -> [String] {
        guard !paths.isEmpty else {
            throw SVNCommandBuilderError.pathsRequired(command)
        }
        return try safePaths(
            paths,
            root: root,
            emptyMeansRoot: false,
            escapePegRevision: escapePegRevision
        )
    }

    private func safePaths(
        _ paths: [String],
        root: URL,
        emptyMeansRoot: Bool,
        escapePegRevision: Bool
    ) throws -> [String] {
        if paths.isEmpty {
            return emptyMeansRoot ? ["."] : []
        }

        let resolver = try SVNLocalPathResolver(rootURL: root)
        return try paths.map { path in
            let relativePath = try resolver.relativePath(path)
            return escapePegRevision && relativePath.contains("@") ? relativePath + "@" : relativePath
        }
    }

    private func validate(argument: String) throws {
        guard !argument.contains("\0") else {
            throw SVNCommandBuilderError.invalidArgument("NUL bytes are not allowed")
        }
    }
}
