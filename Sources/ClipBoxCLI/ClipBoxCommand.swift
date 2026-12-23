import ClipBoxCore
import Foundation

private let clipBoxVersion = "0.2.0-dev"

private enum CLIError: Error, LocalizedError {
    case missingArgument(String)
    case invalidArgument(String)
    case incomplete

    var errorDescription: String? {
        switch self {
        case .missingArgument(let message), .invalidArgument(let message):
            message
        case .incomplete:
            "The operation did not complete."
        }
    }
}

@main
struct ClipBoxCommand {
    static func main() async {
        do {
            try await run()
        } catch CLIError.incomplete {
            exit(2)
        } catch {
            fputs("clipbox: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func run() async throws {
        var arguments = Array(CommandLine.arguments.dropFirst())
        let wantsJSON = removeFlag("--json", from: &arguments)
        let command = arguments.first ?? "help"
        if !arguments.isEmpty {
            arguments.removeFirst()
        }

        if arguments.contains("--help") || arguments.contains("-h") {
            printHelp(command: command, subcommand: arguments.first)
            return
        }

        switch command {
        case "--version", "-V", "version":
            try validatePositionals(arguments, atMost: 0)
            print("ClipBox \(clipBoxVersion)")

        case "paths":
            try validatePositionals(arguments, atMost: 0)
            try printPaths(json: wantsJSON)

        case "gui":
            try validatePositionals(arguments, atMost: 0)
            try launchGUI()

        case "status":
            try validatePositionals(arguments, atMost: 0)
            let historyCount = try await ClipBoxService().historyCount()
            let tools = await ToolReport.current()
            if wantsJSON {
                try printJSON(StatusPayload(version: clipBoxVersion, tools: tools, historyCount: historyCount))
            } else {
                printStatus(tools: tools, historyCount: historyCount)
            }

        case "inspect":
            try await runInspect(arguments: arguments, json: wantsJSON)

        case "download":
            try await runDownload(arguments: arguments, json: wantsJSON)

        case "session":
            try await runSession(arguments: arguments, json: wantsJSON)

        case "scan", "sync":
            var remaining = arguments
            let options = try takeRunOptions(from: &remaining, isSync: command == "sync")
            let request = try takeCollectionRequest(from: &remaining, limit: options.limit)
            try await runCollection(request, options: options, isSync: command == "sync", json: wantsJSON)

        case "issues":
            try runIssues(arguments: arguments, json: wantsJSON)

        case "history":
            try await runHistory(arguments: arguments, json: wantsJSON)

        case "backup":
            try await runBackup(arguments: arguments, json: wantsJSON)

        case "adapter":
            try await runAdapter(arguments: arguments, json: wantsJSON)

        case "config":
            try runConfig(arguments: arguments, json: wantsJSON)

        case "help", "--help", "-h":
            try validatePositionals(arguments, atMost: 0)
            printHelp()

        default:
            throw CLIError.invalidArgument("Unknown command: \(command). Run `clipbox help` for usage.")
        }
    }

    private static func runAdapter(arguments: [String], json: Bool) async throws {
        var arguments = arguments
        let subcommand = arguments.first ?? "list"
        if !arguments.isEmpty {
            arguments.removeFirst()
        }

        switch subcommand {
        case "init":
            try validatePositionals(arguments, atMost: 1)
            guard let id = arguments.first else {
                throw CLIError.missingArgument("Usage: clipbox adapter init <id>")
            }
            let manager = PrivateAdapterManager()
            let directory = try await manager.initialize(id: id)
            print("Private adapter scaffold created")
            print("  id\t\(id)")
            print("  path\t\(directory.path)")
            print("  next\tAsk an AI coding agent to customize adapter.py using docs/private-adapter-protocol.md")

        case "list":
            try validatePositionals(arguments, atMost: 0)
            let manager = PrivateAdapterManager()
            let manifests = try await manager.list()
            if json {
                try printJSON(manifests)
            } else if manifests.isEmpty {
                print("No private adapters installed.")
            } else {
                for manifest in manifests {
                    let collections = manifest.collections.map(\.id).joined(separator: ",")
                    print("\(manifest.id)\t\(manifest.displayName)\t\(collections)")
                }
            }

        case "path":
            try validatePositionals(arguments, atMost: 1)
            guard let id = arguments.first else {
                throw CLIError.missingArgument("Usage: clipbox adapter path <id>")
            }
            let manager = PrivateAdapterManager()
            print(try await manager.directory(id: id).path)

        case "doctor":
            try validatePositionals(arguments, atMost: 1)
            guard let id = arguments.first else {
                throw CLIError.missingArgument("Usage: clipbox adapter doctor <id> [--json]")
            }
            let manager = PrivateAdapterManager()
            let response = try await manager.doctor(id: id, journal: IssueJournal())
            if json {
                try printJSON(response)
            } else {
                print("adapter\t\(id)")
                print("ok\t\(response.ok ? "yes" : "no")")
                if let message = response.message {
                    print("message\t\(message)")
                }
            }

        case "scan", "sync":
            try await runPrivateAdapterCollection(
                subcommand: subcommand,
                arguments: arguments,
                json: json
            )

        default:
            throw CLIError.invalidArgument("Unknown adapter command: \(subcommand)")
        }
    }

    private static func runPrivateAdapterCollection(
        subcommand: String,
        arguments: [String],
        json: Bool
    ) async throws {
        guard arguments.count >= 2 else {
            throw CLIError.missingArgument(
                "Usage: clipbox adapter \(subcommand) <id> <collection> [--browser <browser>] [--limit <n>|--all] [--dry-run] [--output <folder>] [--json]"
            )
        }
        try validatePositionals(Array(arguments.prefix(2)), atMost: 2)
        var remaining = Array(arguments.dropFirst(2))
        let options = try takeRunOptions(from: &remaining, isSync: subcommand == "sync")
        let browser = try parseBrowser(try removeOption("--browser", from: &remaining)) ?? .safari
        try validatePositionals(remaining, atMost: 0)
        let request = CollectionRequest(
            adapter: arguments[0], collection: arguments[1],
            session: BrowserSession(browser: browser), limit: options.limit
        )
        try await runCollection(request, options: options, isSync: subcommand == "sync", json: json)
    }

    private static func runInspect(arguments: [String], json: Bool) async throws {
        var arguments = arguments
        let session = try takeSession(from: &arguments)
        try validatePositionals(arguments, atMost: 1)
        guard let url = arguments.first else {
            throw CLIError.missingArgument("Usage: clipbox inspect <url> [--browser <browser>] [--profile <directory>] [--json]")
        }
        let inspection = try await ClipBoxService().inspect(url: url, session: session)
        if json {
            try printJSON(inspection)
            return
        }
        print("item\tstate\ttype\tid\tresolution\ttitle")
        for (index, asset) in inspection.assets.enumerated() {
            let media = asset.media
            let size = media.width.flatMap { width in media.height.map { "\(width)x\($0)" } } ?? "-"
            print("\(index + 1)\t\(asset.alreadyDownloaded ? "archived" : "new")\t\(asset.mediaType.rawValue)\t\(asset.id)\t\(size)\t\(media.title ?? "(untitled)")")
        }
        for asset in inspection.assets where !asset.media.formats.isEmpty { printFormats(asset.media) }
    }

    private static func runDownload(arguments: [String], json: Bool) async throws {
        var arguments = arguments
        let force = removeFlag("--force", from: &arguments)
        let output = try takeOutput(from: &arguments)
        let session = try takeSession(from: &arguments)
        let mediaTypes = try parseMediaTypes(try removeOption("--media-types", from: &arguments))
        let numbers = try removeOption("--items", from: &arguments).map(parseItemNumbers)
        try validatePositionals(arguments, atMost: 1)
        guard let url = arguments.first else {
            throw CLIError.missingArgument("Usage: clipbox download <url> [--items <1,3>] [--media-types <types>] [--output <folder>] [--browser <browser>] [--force] [--json]")
        }

        let service = try ClipBoxService()
        let assets = try await service.inspect(url: url, session: session).assets
        if let missing = numbers?.first(where: { !assets.indices.contains($0 - 1) }) {
            throw CLIError.invalidArgument("Item \(missing) does not exist; this link has \(assets.count) item(s).")
        }
        let selected = assets.enumerated()
            .filter { numbers?.contains($0.offset + 1) ?? true }
            .map(\.element).filter { mediaTypes.contains($0.mediaType) }
        guard !selected.isEmpty else {
            throw CLIError.invalidArgument("This link has no media of the selected types.")
        }

        var results: [DownloadPayload] = []
        let showsProgress = !json && isatty(STDERR_FILENO) == 1
        for asset in selected {
            do {
                let outcome = try await service.download(
                    asset, session: session, outputDirectory: output, force: force,
                    onProgress: showsProgress ? printProgress : nil
                )
                results.append(DownloadPayload(outcome))
            } catch {
                results.append(DownloadPayload(asset, error: error))
            }
            if showsProgress { fputs("\u{1B}[2K\r", stderr) }
            if !json, let result = results.last { print(result.line) }
        }
        if json { try printJSON(results) }
        if results.contains(where: { $0.error != nil }) { throw CLIError.incomplete }
    }

    @Sendable private static func printProgress(_ progress: TransferProgress) {
        let text = switch progress.phase {
        case .receiving: progress.fraction.map { "Downloading \(Int($0 * 100))%" } ?? "Downloading"
        case .processing: "Finishing"
        }
        fputs("\u{1B}[2K\r\(text)", stderr)
    }

    private static func parseItemNumbers(_ value: String) throws -> Set<Int> {
        let numbers = value.split(separator: ",").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard !numbers.isEmpty, numbers.allSatisfy({ ($0 ?? 0) > 0 }) else {
            throw CLIError.invalidArgument("--items takes item numbers from `clipbox inspect`, for example 1,3")
        }
        return Set(numbers.compactMap { $0 })
    }

    private static func runSession(arguments: [String], json: Bool) async throws {
        var remaining = arguments
        let operation = remaining.isEmpty ? "list" : remaining.removeFirst()
        if operation == "list" {
            try validatePositionals(remaining, atMost: 0)
            let discovery = BrowserSessionDiscovery.report()
            if json {
                let sessions = discovery.sessions.map { session in
                    ListedSession(
                        browser: session.browser,
                        profile: session.profile,
                        container: session.container,
                        label: discovery.labels[session.id] ?? session.displayName
                    )
                }
                try printJSON(SessionListPayload(sessions: sessions, issues: discovery.issues))
                return
            }
            for session in discovery.sessions {
                print("\(session.browser.rawValue)\t\(discovery.labels[session.id] ?? session.displayName)")
            }
            for issue in discovery.issues {
                print("issue\t\(issue.browser.rawValue)\t\(issue.kind.rawValue)\t\(issue.message)")
            }
            return
        }
        guard operation == "check" else {
            throw CLIError.invalidArgument("Usage: clipbox session list | check --browser <browser> [--profile <directory>] [--container <name>] [--username <expected-handle>]")
        }
        let session = try takeSession(from: &remaining) ?? BrowserSession(browser: .chrome)
        let handle = try removeOption("--username", from: &remaining)
        try validatePositionals(remaining, atMost: 0)
        let result = try await GalleryDlClient().checkSession(session, handle: handle, journal: IssueJournal())
        if json {
            try printJSON(SessionCheckPayload(
                session: result.session, connected: result.connected, message: result.message,
                checkedAt: result.checkedAt
            ))
        } else {
            print("\(session.browser.displayName)\t\(result.connected ? "connected" : "not connected")\t\(result.message)")
        }
        if !result.connected { throw CLIError.incomplete }
    }

    /// Scan and sync, for built-in collections and private adapters alike.
    private static func runCollection(
        _ request: CollectionRequest, options: RunOptions, isSync: Bool, json: Bool
    ) async throws {
        let service = try CollectionService()
        guard isSync else {
            let result = try await service.scan(request)
            if json {
                try printJSON(result)
                return
            }
            print("collections\t\(result.collections.joined(separator: " + "))")
            print("entries\t\(result.scannedOccurrences)")
            print("unique-media\t\(result.uniqueMediaCount)")
            print("unarchived\t\(result.unarchivedCount)")
            print("")
            for item in result.items {
                let state = item.alreadyDownloaded ? "archived" : (item.previouslySeen ? "seen" : "new")
                print("\(state)\t\(item.collections.joined(separator: "+"))\t\(item.item.mediaType.rawValue)\t\(item.item.mediaID)\t\(item.item.title ?? "(untitled)")")
            }
            return
        }

        let result = try await service.sync(request, outputDirectory: options.output, dryRun: options.dryRun)
        if json {
            try printJSON(result)
        } else {
            print("collections\t\(result.collections.joined(separator: " + "))")
            print("entries\t\(result.scannedOccurrences)")
            print("unique-media\t\(result.uniqueMedia)")
            print("unarchived\t\(result.unarchived)")
            print("downloaded\t\(result.downloaded)")
            print("skipped-archived\t\(result.skippedAlreadyArchived)")
            print("failed\t\(result.failed)")
            print("remaining\t\(result.remaining)")
            if let reason = result.stoppedReason { print("stopped\t\(reason)") }
            if result.dryRun { print("note\tDry run: nothing was downloaded or recorded.") }
            for failure in result.failures {
                print("failure\t\(failure.mediaID)\t\(failure.sourceURL)\t\(failure.error)")
            }
        }
        if !result.isComplete { throw CLIError.incomplete }
    }

    private static func runIssues(arguments: [String], json: Bool) throws {
        var arguments = arguments
        let next = removeFlag("--next", from: &arguments)
        let id = try removeOption("--id", from: &arguments)
        let acknowledge = try removeOption("--acknowledge", from: &arguments)
        let revision = try removeOption("--revision", from: &arguments)
        try validatePositionals(arguments, atMost: 0)
        guard [next, id != nil, acknowledge != nil].filter({ $0 }).count <= 1,
              (acknowledge != nil) == (revision != nil) else {
            throw CLIError.invalidArgument("Choose --next, --id, or --acknowledge with --revision.")
        }
        let journal = IssueJournal()
        func display(_ issue: ImprovementIssue?) throws {
            if json {
                try printJSON(issue)
            } else if let issue {
                print("\(issue.id)\t\(issue.disposition.rawValue)\t\(issue.occurrences) occurrences / \(issue.affectedRuns) runs\t\(issue.reviewed ? "reviewed" : "unreviewed")\t\(issue.revision.uuidString)")
            } else {
                print("No unreviewed investigation candidate.")
            }
        }
        if let acknowledge, let revision {
            guard let value = UUID(uuidString: revision) else {
                throw CLIError.invalidArgument("--revision must be a UUID from the current issue.")
            }
            try display(journal.acknowledge(id: acknowledge, revision: value))
        } else if next {
            try display(journal.next())
        } else {
            let report = try journal.report()
            if let id {
                guard let issue = report.issues.first(where: { $0.id == id }) else { throw IssueJournalError.notFound }
                try display(issue)
            } else if json {
                try printJSON(report)
            } else {
                if report.issues.isEmpty { print("No retained issues. This does not prove that unobserved operations succeeded.") }
                for issue in report.issues { try display(issue) }
                for operation in report.operations {
                    print("\(operation.scope.rawValue).\(operation.stage.rawValue)\tcompleted=\(operation.completedRuns) failed=\(operation.failedRuns) interrupted=\(operation.interruptedRuns)")
                }
            }
        }
    }

    private static func runHistory(arguments: [String], json: Bool) async throws {
        var arguments = arguments
        if let subcommand = arguments.first, subcommand == "export" || subcommand == "import" {
            arguments.removeFirst()
            try await runHistoryExchange(
                subcommand: subcommand,
                arguments: arguments,
                json: json
            )
            return
        }

        let rawLimit = try removeOption("--limit", from: &arguments)
        try validatePositionals(arguments, atMost: 0)
        let limit = try rawLimit.map {
            guard let parsed = Int($0), parsed > 0 else {
                throw CLIError.invalidArgument("--limit must be a positive integer")
            }
            return parsed
        } ?? 50

        let service = try ClipBoxService()
        let records = try await service.recentHistory(limit: limit)
        if json {
            try printJSON(records)
            return
        }

        if records.isEmpty {
            print("No archive history yet.")
            return
        }

        for record in records {
            let title = record.title ?? "(untitled)"
            let timestamp = record.downloadedAt ?? record.firstSeenAt
            print("\(timestamp)\t\(record.status.rawValue)\t\(record.site):\(record.mediaID)\t\(title)")
        }
    }

    private static func runHistoryExchange(
        subcommand: String,
        arguments: [String],
        json: Bool
    ) async throws {
        var arguments = arguments
        let rawFormat = try removeOption("--format", from: &arguments)
        let format: HistoryExchangeFormat?
        if let rawFormat {
            guard let parsed = HistoryExchangeFormat(rawValue: rawFormat.lowercased()) else {
                throw CLIError.invalidArgument("--format must be jsonl, csv, or xlsx")
            }
            format = parsed
        } else {
            format = nil
        }

        try validatePositionals(arguments, atMost: 1)
        guard let path = arguments.first else {
            throw CLIError.missingArgument(
                "Usage: clipbox history \(subcommand) <file> [--format <jsonl|csv|xlsx>] [--json]"
            )
        }
        let fileURL = URL(
            fileURLWithPath: NSString(string: path).expandingTildeInPath,
            isDirectory: false
        )
        let service = try HistoryExchangeService()

        switch subcommand {
        case "export":
            let result = try await service.export(to: fileURL, format: format)
            if json {
                try printJSON(result)
            } else {
                print("History exported")
                print("  format\t\(result.format.rawValue)")
                print("  records\t\(result.recordCount)")
                print("  file\t\(result.path)")
            }
        case "import":
            let result = try await service.importHistory(from: fileURL, format: format)
            if json {
                try printJSON(result)
            } else {
                print("History imported by merge")
                print("  format\t\(result.format.rawValue)")
                print("  processed\t\(result.recordsProcessed)")
                print("  newly-added\t\(result.recordsAdded)")
                print("  final-records\t\(result.finalRecordCount)")
            }
        default:
            throw CLIError.invalidArgument("Unknown history exchange command: \(subcommand)")
        }
    }

    private static func runBackup(arguments: [String], json: Bool) async throws {
        var arguments = arguments
        let subcommand = arguments.first ?? "create"
        if !arguments.isEmpty {
            arguments.removeFirst()
        }

        switch subcommand {
        case "create":
            try validatePositionals(arguments, atMost: 1)
            let destination = arguments.first.map {
                URL(
                    fileURLWithPath: NSString(string: $0).expandingTildeInPath,
                    isDirectory: false
                )
            }
            let service = try BackupService()
            let result = try await service.createBackup(at: destination)
            if json {
                try printJSON(result)
            } else {
                print("Backup created")
                print("  records\t\(result.recordCount)")
                print("  file\t\(result.path)")
            }

        case "restore":
            let restorePreferences = removeFlag("--restore-preferences", from: &arguments)
            try validatePositionals(arguments, atMost: 1)
            guard let source = arguments.first else {
                throw CLIError.missingArgument(
                    "Usage: clipbox backup restore <file.clipboxbackup> [--restore-preferences] [--json]"
                )
            }
            let sourceURL = URL(
                fileURLWithPath: NSString(string: source).expandingTildeInPath,
                isDirectory: false
            )
            let service = try BackupService()
            let result = try await service.restoreBackup(
                from: sourceURL,
                restorePreferences: restorePreferences
            )
            if json {
                try printJSON(result)
            } else {
                print("Backup restored by merge")
                print("  backup-records\t\(result.backupRecordCount)")
                print("  processed\t\(result.recordsProcessed)")
                print("  newly-added\t\(result.recordsAdded)")
                print("  final-records\t\(result.finalRecordCount)")
                print("  preferences-restored\t\(result.preferencesRestored ? "yes" : "no")")
            }

        default:
            throw CLIError.invalidArgument("Unknown backup command: \(subcommand)")
        }
    }

    private static func runConfig(arguments: [String], json: Bool) throws {
        let subcommand = arguments.first ?? "show"
        switch subcommand {
        case "show":
            try validatePositionals(Array(arguments.dropFirst()), atMost: 0)
            let preferences = try ClipBoxPreferencesStore.load()
            if json {
                try printJSON(preferences)
            } else {
                print("output\t\(preferences.resolvedOutputDirectory.path)")
            }

        case "output":
            try validatePositionals(Array(arguments.dropFirst()), atMost: 1)
            guard arguments.count >= 2 else {
                throw CLIError.missingArgument("Usage: clipbox config output <folder|default>")
            }
            let value = arguments[1]
            let preferences = try ClipBoxPreferencesStore.update {
                $0.outputDirectoryPath = value == "default" ? nil : NSString(string: value).expandingTildeInPath
            }
            print(preferences.resolvedOutputDirectory.path)

        default:
            throw CLIError.invalidArgument("Unknown config command: \(subcommand)")
        }
    }

    private static func printPaths(json: Bool) throws {
        let payload = PathsPayload(
            downloads: ClipBoxPaths.defaultDownloadDirectory.path,
            applicationSupport: ClipBoxPaths.applicationSupportDirectory.path,
            archiveDatabase: ClipBoxPaths.archiveDatabaseURL.path,
            adapters: ClipBoxPaths.adaptersDirectory.path
        )
        if json {
            try printJSON(payload)
        } else {
            print("downloads\t\(payload.downloads)")
            print("application-support\t\(payload.applicationSupport)")
            print("archive-database\t\(payload.archiveDatabase)")
            print("adapters\t\(payload.adapters)")
        }
    }

    private static func printStatus(tools: ToolReport, historyCount: Int) {
        print("ClipBox \(clipBoxVersion)")
        print("archive-records\t\(historyCount)")
        for tool in tools.all {
            print("\(tool.name)\t\(tool.isAvailable ? "available" : "missing")\(tool.version.map { " (\($0))" } ?? "")")
        }
        if !tools.missing.isEmpty {
            print("")
            print("Install the missing tools: brew install \(tools.missing.map(\.name).joined(separator: " "))")
        }
    }

    private static func printFormats(_ media: MediaMetadata) {
        print("")
        print("format\tresolution\tfps\tbitrate\text\tvideo\taudio")
        for format in media.formats {
            let bitrate = format.totalBitrateKbps.map { String(format: "%.0f kbps", $0) } ?? "-"
            let fps = format.fps.map { String(format: "%.2g", $0) } ?? "-"
            print("\(format.formatID)\t\(format.resolutionDescription)\t\(fps)\t\(bitrate)\t\(format.extensionName ?? "-")\t\(format.videoCodec ?? "-")\t\(format.audioCodec ?? "-")")
        }
    }

    private static func printHelp(command: String? = nil, subcommand: String? = nil) {
        let session = "[--browser <browser>] [--profile <directory>] [--container <name>]"
        let range = "[--limit <n>|--all]"
        let usage = [
            "clipbox status [--json]",
            "clipbox gui",
            "clipbox paths [--json]",
            "clipbox inspect <url> \(session) [--json]",
            "clipbox download <url> [--items <1,3>] [--media-types <types>] [--output <folder>] \(session) [--force] [--json]",
            "clipbox session list [--json]",
            "clipbox session check \(session) [--username <expected-handle>] [--json]",
            "clipbox scan x <bookmarks|likes|all> [--username <handle>] [--media-types <types>] \(session) \(range) [--json]",
            "clipbox scan youtube <liked|watch-later|all> \(session) \(range) [--json]",
            "clipbox scan instagram saved \(session) \(range) [--json]",
            "clipbox sync <x|youtube|instagram> <collection> [scan options] [--dry-run] [--output <folder>] [--json]",
            "clipbox issues [--next | --id <id> | --acknowledge <id> --revision <uuid>] [--json]",
            "clipbox history [--limit <n>] [--json]",
            "clipbox history export <file.{jsonl|csv|xlsx}> [--format <format>] [--json]",
            "clipbox history import <file.{jsonl|csv}> [--format <format>] [--json]",
            "clipbox backup create [file.clipboxbackup] [--json]",
            "clipbox backup restore <file.clipboxbackup> [--restore-preferences] [--json]",
            "clipbox adapter init <id>",
            "clipbox adapter list [--json]",
            "clipbox adapter path <id>",
            "clipbox adapter doctor <id> [--json]",
            "clipbox adapter scan <id> <collection> [--browser safari] \(range) [--json]",
            "clipbox adapter sync <id> <collection> [--browser safari] \(range) [--dry-run] [--output <folder>] [--json]",
            "clipbox config show [--json]",
            "clipbox config output <folder|default>",
            "clipbox --version",
        ]
        var matching = usage
        if let command, !["help", "--help", "-h"].contains(command) {
            let prefix = "clipbox " + command
            matching = usage.filter { $0 == prefix || $0.hasPrefix(prefix + " ") }
            if let subcommand {
                let nestedPrefix = prefix + " " + subcommand
                let nested = matching.filter { $0 == nestedPrefix || $0.hasPrefix(nestedPrefix + " ") }
                if !nested.isEmpty { matching = nested }
            }
        }
        print("ClipBox \(clipBoxVersion) — Native macOS media download and archive toolkit.")
        print("\nUsage:")
        for line in matching.isEmpty ? usage : matching {
            print("  \(line)")
        }
        print("""

        Media types: videos, photos, animated, all (comma-separated).
        Collections default to Chrome and the newest 100 entries. X Likes needs --username.
        Exit codes: 0 finished, 1 could not run, 2 ran but some items failed or remain.
        """)
    }

    private static func removeFlag(_ flag: String, from arguments: inout [String]) -> Bool {
        guard let index = arguments.firstIndex(of: flag) else {
            return false
        }
        arguments.remove(at: index)
        return true
    }

    private static func removeOption(_ option: String, from arguments: inout [String]) throws -> String? {
        guard let index = arguments.firstIndex(of: option) else {
            return nil
        }
        let valueIndex = arguments.index(after: index)
        guard valueIndex < arguments.endIndex, !arguments[valueIndex].hasPrefix("-") else {
            throw CLIError.missingArgument("\(option) requires a value")
        }
        let value = arguments[valueIndex]
        arguments.remove(at: valueIndex)
        arguments.remove(at: index)
        return value
    }

    private static func validatePositionals(_ arguments: [String], atMost count: Int) throws {
        if let option = arguments.first(where: { $0.hasPrefix("-") }) {
            throw CLIError.invalidArgument("Unexpected option: \(option)")
        }
        if arguments.count > count {
            throw CLIError.invalidArgument("Unexpected arguments: \(arguments.dropFirst(count).joined(separator: " "))")
        }
    }

    private static func parseBrowser(_ rawValue: String?) throws -> BrowserCookieSource? {
        guard let rawValue else { return nil }
        guard let browser = BrowserCookieSource(rawValue: rawValue.lowercased()) else {
            let supported = BrowserCookieSource.allCases.map(\.rawValue).joined(separator: ", ")
            throw CLIError.invalidArgument("Unsupported browser `\(rawValue)`. Supported: \(supported)")
        }
        return browser
    }

    private static func takeSession(from arguments: inout [String]) throws -> BrowserSession? {
        let browser = try parseBrowser(try removeOption("--browser", from: &arguments))
        let profile = try removeOption("--profile", from: &arguments)
        let container = try removeOption("--container", from: &arguments)
        guard let browser else {
            guard profile == nil, container == nil else {
                throw CLIError.missingArgument("--profile and --container need --browser.")
            }
            return nil
        }
        return BrowserSession(browser: browser, profile: profile, container: container)
    }

    private static func takeOutput(from arguments: inout [String]) throws -> URL? {
        try removeOption("--output", from: &arguments).map {
            URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath, isDirectory: true)
        }
    }

    private static func takeRunOptions(from arguments: inout [String], isSync: Bool) throws -> RunOptions {
        let all = removeFlag("--all", from: &arguments)
        let rawLimit = try removeOption("--limit", from: &arguments)
        if all, rawLimit != nil { throw CLIError.invalidArgument("Use either --all or --limit, not both.") }
        let limit = try rawLimit.map {
            guard let value = Int($0), value > 0 else {
                throw CLIError.invalidArgument("--limit must be a positive integer")
            }
            return value
        }
        return RunOptions(
            limit: all ? nil : limit ?? 100,
            dryRun: isSync && removeFlag("--dry-run", from: &arguments),
            output: isSync ? try takeOutput(from: &arguments) : nil
        )
    }

    private static func takeCollectionRequest(from arguments: inout [String], limit: Int?) throws -> CollectionRequest {
        let session = try takeSession(from: &arguments) ?? BrowserSession(browser: .chrome)
        let handle = try removeOption("--username", from: &arguments)
        let mediaTypes = try parseMediaTypes(try removeOption("--media-types", from: &arguments))
        try validatePositionals(arguments, atMost: 2)
        let collections: [BuiltInCollection] = arguments.count < 2 ? [] : {
            switch (arguments[0].lowercased(), arguments[1].lowercased()) {
            case ("x", "all"), ("twitter", "all"): [.xLikes, .xBookmarks]
            case ("youtube", "all"): [.youtubeLiked, .youtubeWatchLater]
            default: BuiltInCollection.resolve(site: arguments[0], collection: arguments[1]).map { [$0] } ?? []
            }
        }()
        guard !collections.isEmpty else {
            throw CLIError.missingArgument(
                "Collection must be `x bookmarks|likes|all`, `youtube liked|watch-later|all`, or `instagram saved`."
            )
        }
        return try CollectionRequest(
            collections: collections, session: session, handle: handle, mediaTypes: mediaTypes, limit: limit
        )
    }

    private static func parseMediaTypes(_ rawValue: String?) throws -> MediaTypeSelection {
        guard let rawValue else {
            return .all
        }

        var types = Set<MediaAssetType>()
        for rawToken in rawValue.split(separator: ",") {
            let token = rawToken
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            switch token {
            case "all":
                return .all
            case "video", "videos":
                types.insert(.video)
            case "photo", "photos", "image", "images":
                types.insert(.photo)
            case "animated", "animation", "animations", "gif", "gifs", "animated-gif", "animated_gif":
                types.insert(.animated)
            case "":
                continue
            default:
                throw CLIError.invalidArgument(
                    "Unsupported media type `\(rawToken)`. Use videos, photos, animated, or all."
                )
            }
        }

        guard !types.isEmpty else {
            throw CLIError.invalidArgument("--media-types must select at least one media type.")
        }
        return MediaTypeSelection(types: types)
    }

    private static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        print(String(decoding: data, as: UTF8.self))
    }

    private static func launchGUI() throws {
        let environment = ProcessInfo.processInfo.environment
        let appDirectory = environment["CLIPBOX_APP_INSTALL_DIR"]
            .map { NSString(string: $0).expandingTildeInPath }
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications", isDirectory: true)
                .path
        let appURL = URL(fileURLWithPath: appDirectory, isDirectory: true)
            .appendingPathComponent("ClipBox.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            throw CLIError.invalidArgument(
                "ClipBox.app is not installed at \(appURL.path). Run tools/install-dev.sh from the source checkout first."
            )
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [appURL.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CLIError.invalidArgument("macOS could not open \(appURL.path)")
        }
    }
}

private struct ListedSession: Encodable {
    let browser: BrowserCookieSource
    let profile: String?
    let container: String?
    let label: String
}

private struct SessionListPayload: Encodable {
    let sessions: [ListedSession]
    let issues: [BrowserSessionDiscoveryIssue]
}

private struct SessionCheckPayload: Encodable {
    let session: BrowserSession
    let connected: Bool
    let message: String
    let checkedAt: Date
}

private struct StatusPayload: Encodable {
    let version: String
    let tools: ToolReport
    let historyCount: Int
}

private struct DownloadPayload: Encodable {
    let status: String
    let media: MediaMetadata
    var outputPath: String?
    var error: String?

    init(_ outcome: DownloadOutcome) {
        switch outcome {
        case .downloaded(let media, let path):
            (status, self.media, outputPath) = ("downloaded", media, path)
        case .skippedAlreadyArchived(let media, let path):
            (status, self.media, outputPath) = ("alreadyArchived", media, path)
        }
    }

    init(_ asset: MediaAsset, error: Error) {
        (status, media, self.error) = ("failed", asset.media, error.localizedDescription)
    }

    var line: String {
        [status, "\(media.site):\(media.mediaID)", error ?? outputPath ?? "-"].joined(separator: "\t")
    }
}

private struct PathsPayload: Codable {
    let downloads: String
    let applicationSupport: String
    let archiveDatabase: String
    let adapters: String
}

private struct RunOptions {
    let limit: Int?
    let dryRun: Bool
    let output: URL?
}
