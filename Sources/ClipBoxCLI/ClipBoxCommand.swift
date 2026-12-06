import ClipBoxCore
import Foundation

private let clipBoxVersion = "0.2.0-dev"

private enum CLIError: Error, LocalizedError {
    case missingArgument(String)
    case invalidArgument(String)
    case incompleteSync

    var errorDescription: String? {
        switch self {
        case .missingArgument(let message), .invalidArgument(let message):
            message
        case .incompleteSync:
            "Sync did not complete."
        }
    }
}

@main
struct ClipBoxCommand {
    static func main() async {
        do {
            try await run()
        } catch CLIError.incompleteSync {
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
            let service = try ClipBoxService()
            let dependencies = await service.dependencyStatus()
            let historyCount = try await service.historyCount()
            if wantsJSON {
                try printJSON(StatusPayload(dependencies: dependencies, historyCount: historyCount))
            } else {
                printStatus(dependencies: dependencies, historyCount: historyCount)
            }

        case "formats":
            try await runFormats(arguments: arguments, json: wantsJSON)

        case "download":
            try await runDownload(arguments: arguments, json: wantsJSON)

        case "session":
            try await runSession(arguments: arguments, json: wantsJSON)

        case "scan":
            try await runCollectionScan(arguments: arguments, json: wantsJSON)

        case "sync":
            try await runCollectionSync(arguments: arguments, json: wantsJSON)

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
            let response = try await manager.observedDoctor(id: id)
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
                "Usage: clipbox adapter \(subcommand) <id> <collection> [--browser chrome] [--limit <n>|--all] [--dry-run] [--output <folder>] [--json]"
            )
        }
        try validatePositionals(Array(arguments.prefix(2)), atMost: 2)
        let adapterID = arguments[0]
        let collection = arguments[1]
        var remaining = Array(arguments.dropFirst(2))
        let all = removeFlag("--all", from: &remaining)
        let dryRun = subcommand == "sync" && removeFlag("--dry-run", from: &remaining)
        let rawBrowser = try removeOption("--browser", from: &remaining) ?? BrowserCookieSource.safari.rawValue
        guard let browser = try parseBrowser(rawBrowser) else {
            throw CLIError.invalidArgument("A browser source is required.")
        }
        let rawLimit = try removeOption("--limit", from: &remaining)
        let output = subcommand == "sync" ? try removeOption("--output", from: &remaining) : nil
        if all, rawLimit != nil {
            throw CLIError.invalidArgument("Use either --all or --limit, not both.")
        }
        let limit: Int?
        if all {
            limit = nil
        } else if let rawLimit {
            guard let parsed = Int(rawLimit), parsed > 0 else {
                throw CLIError.invalidArgument("--limit must be a positive integer")
            }
            limit = parsed
        } else {
            limit = 100
        }
        guard remaining.isEmpty else {
            throw CLIError.invalidArgument("Unexpected adapter arguments: \(remaining.joined(separator: " "))")
        }

        let service = try PrivateAdapterSyncService()
        if subcommand == "scan" {
            let result = try await service.scan(
                adapterID: adapterID,
                collection: collection,
                browser: browser,
                limit: limit
            )
            if json {
                try printJSON(result)
            } else {
                print("adapter\t\(adapterID)")
                print("collection\t\(collection)")
                print("scanned\t\(result.items.count)")
                print("unarchived\t\(result.unarchivedCount)")
                for item in result.items {
                    let state = item.alreadyDownloaded ? "archived" : (item.previouslySeen ? "seen" : "new")
                    print("\(state)\t\(item.item.mediaID)\t\(item.item.title ?? "(untitled)")")
                }
            }
            return
        }

        let outputURL = output.map {
            URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath, isDirectory: true)
        }
        let result = try await service.sync(
            adapterID: adapterID,
            collection: collection,
            browser: browser,
            outputDirectory: outputURL,
            limit: limit,
            dryRun: dryRun
        )
        if json {
            try printJSON(result)
        } else {
            print("adapter\t\(adapterID)")
            print("collection\t\(collection)")
            print("scanned\t\(result.scanned)")
            print("unarchived\t\(result.unarchived)")
            print("downloaded\t\(result.downloaded)")
            print("skipped-archived\t\(result.skippedAlreadyArchived)")
            print("failed\t\(result.failed)")
            print("dry-run\t\(result.dryRun ? "yes" : "no")")
            for failure in result.failures {
                print("failure\t\(failure.mediaID)\t\(failure.error)")
            }
        }
        try checkSyncCompletion(failed: result.failed)
    }

    private static func runFormats(arguments: [String], json: Bool) async throws {
        var arguments = arguments
        let browser = try parseBrowser(try removeOption("--browser", from: &arguments))
        try validatePositionals(arguments, atMost: 1)
        guard let url = arguments.first else {
            throw CLIError.missingArgument("Usage: clipbox formats <url> [--browser <browser>] [--json]")
        }
        let service = try ClipBoxService()
        let media = try await service.inspect(url: url, cookiesFromBrowser: browser)
        if json {
            try printJSON(media)
        } else {
            printFormats(media)
        }
    }

    private static func runDownload(arguments: [String], json: Bool) async throws {
        var arguments = arguments
        let force = removeFlag("--force", from: &arguments)
        let output = try removeOption("--output", from: &arguments)
        let browser = try parseBrowser(try removeOption("--browser", from: &arguments))
        try validatePositionals(arguments, atMost: 1)
        guard let url = arguments.first else {
            throw CLIError.missingArgument("Usage: clipbox download <url> [--output <folder>] [--browser <browser>] [--force] [--json]")
        }

        let outputURL = output.map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath, isDirectory: true) }
        let service = try ClipBoxService()
        let outcome = try await service.download(
            url: url,
            outputDirectory: outputURL,
            force: force,
            cookiesFromBrowser: browser
        )

        if json {
            try printJSON(outcome)
            return
        }

        switch outcome {
        case .downloaded(let media, let outputPath):
            print("Downloaded")
            print("  title\t\(media.title ?? "(untitled)")")
            print("  id\t\(media.site):\(media.mediaID)")
            print("  file\t\(outputPath)")
        case .skippedAlreadyArchived(let media, let previousPath):
            print("Skipped: already archived")
            print("  title\t\(media.title ?? "(untitled)")")
            print("  id\t\(media.site):\(media.mediaID)")
            if let previousPath {
                print("  previous-file\t\(previousPath)")
            }
        }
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
        let browser = try parseBrowser(try removeOption("--browser", from: &remaining) ?? "chrome") ?? .chrome
        let profile = try removeOption("--profile", from: &remaining)
        let container = try removeOption("--container", from: &remaining)
        let username = try removeOption("--username", from: &remaining)
        guard remaining.isEmpty else { throw CLIError.invalidArgument("Unexpected session check arguments") }
        let result = try await GalleryDlClient().checkSession(
            BrowserSession(browser: browser, profile: profile, container: container), accountName: username, journal: IssueJournal()
        )
        if json {
            try printJSON(SessionCheckPayload(
                session: result.session, connected: result.connected, message: result.message,
                failureKind: result.failureKind?.rawValue, checkedAt: result.checkedAt
            ))
        } else {
            print("\(browser.displayName)\t\(result.connected ? "connected" : "not connected")\t\(result.message)")
        }
        if !result.connected { throw CLIError.invalidArgument("X session check failed") }
    }

    private static func runCollectionScan(arguments: [String], json: Bool) async throws {
        let options = try parseCollectionOptions(arguments: arguments, allowDryRun: false)
        let service = try CollectionSyncService()
        if options.collections.count == 1, let collection = options.collections.first {
            let result = try await service.scan(
                collection: collection,
                accountName: options.accountName,
                cookiesFromBrowser: options.browser,
                browserProfile: options.profile,
                browserContainer: options.container,
                mediaTypes: options.mediaTypes,
                limit: options.limit
            )

            if json {
                try printJSON(result)
                return
            }

            print(collection.displayName)
            print("scanned\t\(result.items.count)")
            print("unarchived\t\(result.unarchivedCount)")
            print("")
            for item in result.items {
                let state = item.alreadyDownloaded ? "archived" : (item.previouslySeen ? "seen" : "new")
                print("\(state)\t\(item.item.mediaType.rawValue)\t\(item.item.mediaID)\t\(item.item.title ?? "(untitled)")")
            }
            return
        }

        let result = try await service.scan(
            collections: options.collections,
            accountName: options.accountName,
            cookiesFromBrowser: options.browser,
                browserProfile: options.profile,
                browserContainer: options.container,
            mediaTypes: options.mediaTypes,
            limit: options.limit
        )
        if json {
            try printJSON(result)
            return
        }

        print(collectionBatchDisplayName(options.collections))
        print("collection-entries\t\(result.scannedOccurrences)")
        print("unique-media\t\(result.uniqueMediaCount)")
        print("overlap-merged\t\(result.duplicateOccurrencesCollapsed)")
        print("unarchived\t\(result.unarchivedCount)")
        print("")
        for item in result.items {
            let state = item.alreadyDownloaded ? "archived" : (item.previouslySeen ? "seen" : "new")
            let memberships = item.collections.map(\.collectionName).joined(separator: "+")
            print("\(state)\t\(memberships)\t\(item.item.mediaType.rawValue)\t\(item.item.mediaID)\t\(item.item.title ?? "(untitled)")")
        }
    }

    private static func runCollectionSync(arguments: [String], json: Bool) async throws {
        let options = try parseCollectionOptions(arguments: arguments, allowDryRun: true)
        let outputURL = options.output.map {
            URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath, isDirectory: true)
        }
        let service = try CollectionSyncService()
        if options.collections.count == 1, let collection = options.collections.first {
            let result = try await service.sync(
                collection: collection,
                accountName: options.accountName,
                cookiesFromBrowser: options.browser,
                browserProfile: options.profile,
                browserContainer: options.container,
                outputDirectory: outputURL,
                mediaTypes: options.mediaTypes,
                limit: options.limit,
                dryRun: options.dryRun
            )

            if json {
                try printJSON(result)
            } else {
                print("\(collection.displayName) \(result.dryRun ? "preview" : "sync")")
                print("  scanned\t\(result.scanned)")
                print("  unarchived\t\(result.unarchived)")
                print("  downloaded\t\(result.downloaded)")
                print("  skipped-archived\t\(result.skippedAlreadyArchived)")
                print("  failed\t\(result.failed)")
                print("  attempted\t\(result.attempted)")
                print("  remaining\t\(result.remaining)")
                if let reason = result.stoppedReason { print("  stopped\t\(reason)") }
                if result.dryRun {
                    print("  note\tDry run: no collection checkpoint or downloads were written.")
                }
                for failure in result.failures {
                    print("  failure\t\(failure.mediaID)\t\(failure.error)")
                    if let sourceURL = failure.sourceURL { print("  source\t\(failure.mediaID)\t\(sourceURL)") }
                }
            }
            try checkSyncCompletion(
                failed: result.failed, remaining: result.dryRun ? 0 : result.remaining,
                stopped: result.stoppedReason != nil
            )
            return
        }

        let result = try await service.sync(
            collections: options.collections,
            accountName: options.accountName,
            cookiesFromBrowser: options.browser,
            browserProfile: options.profile,
            browserContainer: options.container,
            outputDirectory: outputURL,
            mediaTypes: options.mediaTypes,
            limit: options.limit,
            dryRun: options.dryRun
        )
        if json {
            try printJSON(result)
        } else {
            print("\(collectionBatchDisplayName(options.collections)) \(result.dryRun ? "preview" : "sync")")
            print("  collection-entries\t\(result.scannedOccurrences)")
            print("  unique-media\t\(result.uniqueMedia)")
            print("  overlap-merged\t\(result.duplicatesCollapsed)")
            print("  unarchived\t\(result.unarchived)")
            print("  downloaded\t\(result.downloaded)")
            print("  skipped-archived\t\(result.skippedAlreadyArchived)")
            print("  failed\t\(result.failed)")
            print("  attempted\t\(result.attempted)")
            print("  remaining\t\(result.remaining)")
            if let reason = result.stoppedReason { print("  stopped\t\(reason)") }
            if result.dryRun {
                print("  note\tDry run: no collection checkpoint or downloads were written.")
            }
            for failure in result.failures {
                print("  failure\t\(failure.mediaID)\t\(failure.error)")
                if let sourceURL = failure.sourceURL { print("  source\t\(failure.mediaID)\t\(sourceURL)") }
            }
        }
        try checkSyncCompletion(
            failed: result.failed, remaining: result.dryRun ? 0 : result.remaining,
            stopped: result.stoppedReason != nil
        )
    }

    private static func checkSyncCompletion(failed: Int, remaining: Int = 0, stopped: Bool = false) throws {
        if failed > 0 || remaining > 0 || stopped {
            throw CLIError.incompleteSync
        }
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
            var preferences = try ClipBoxPreferencesStore.load()
            if value == "default" {
                preferences.outputDirectoryPath = nil
            } else {
                preferences.outputDirectoryPath = NSString(string: value).expandingTildeInPath
            }
            try ClipBoxPreferencesStore.save(preferences)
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

    private static func printStatus(dependencies: ClipBoxDependencyStatus, historyCount: Int) {
        print("ClipBox \(clipBoxVersion)")
        print("archive-records\t\(historyCount)")
        print("yt-dlp\t\(dependencies.ytDlp.isAvailable ? "available" : "missing")\(dependencies.ytDlp.version.map { " (\($0))" } ?? "")")
        print("ffmpeg\t\(dependencies.ffmpeg.isAvailable ? "available" : "missing")\(dependencies.ffmpeg.version.map { " (\($0))" } ?? "")")
        print("gallery-dl\t\(dependencies.galleryDl.isAvailable ? "available" : "missing")\(dependencies.galleryDl.version.map { " (\($0))" } ?? "")")
        print("sqlite\t\(dependencies.sqliteVersion)")
        if !dependencies.ytDlp.isAvailable {
            print("")
            print("Install yt-dlp before downloading, for example: brew install yt-dlp")
        }
    }

    private static func printFormats(_ media: MediaMetadata) {
        print(media.title ?? "(untitled)")
        print("site\t\(media.site)")
        print("id\t\(media.mediaID)")
        print("")
        print("format\tresolution\tfps\tbitrate\text\tvideo\taudio")
        for format in media.formats {
            let bitrate = format.totalBitrateKbps.map { String(format: "%.0f kbps", $0) } ?? "-"
            let fps = format.fps.map { String(format: "%.2g", $0) } ?? "-"
            print("\(format.formatID)\t\(format.resolutionDescription)\t\(fps)\t\(bitrate)\t\(format.extensionName ?? "-")\t\(format.videoCodec ?? "-")\t\(format.audioCodec ?? "-")")
        }
    }

    private static func printHelp(command: String? = nil, subcommand: String? = nil) {
        let usage = [
            "clipbox status [--json]",
            "clipbox gui",
            "clipbox paths [--json]",
            "clipbox formats <url> [--browser <browser>] [--json]",
            "clipbox download <url> [--output <folder>] [--browser <browser>] [--force] [--json]",
            "clipbox scan youtube <liked|watch-later> [--media-types videos] [--browser chrome] [--limit <n>|--all] [--json]",
            "clipbox sync youtube <liked|watch-later> [--media-types videos] [--browser chrome] [--limit <n>|--all] [--dry-run] [--output <folder>] [--json]",
            "clipbox session list [--json]",
            "clipbox session check [--browser <browser>] [--profile <directory>] [--container <name>] [--username <expected-handle>] [--json]",
            "clipbox scan x bookmarks [--media-types videos,photos,animated] [--browser chrome] [--limit <n>|--all] [--json]",
            "clipbox scan x likes --username <handle> [--media-types videos,photos,animated] [--browser chrome] [--limit <n>|--all] [--json]",
            "clipbox scan x all --username <handle> [--media-types videos,photos,animated] [--browser chrome] [--limit <n>|--all] [--json]",
            "clipbox sync x <bookmarks|likes|all> [--username <handle>] [--media-types videos,photos,animated] [--browser chrome] [--limit <n>|--all] [--dry-run] [--output <folder>] [--json]",
            "clipbox scan instagram saved [--browser chrome] [--profile <name>] [--limit <n>|--all] [--json]",
            "clipbox sync instagram saved [--browser chrome] [--profile <name>] [--limit <n>|--all] [--dry-run] [--output <folder>] [--json]",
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
            "clipbox adapter scan <id> <collection> [--browser safari] [--limit <n>|--all] [--json]",
            "clipbox adapter sync <id> <collection> [--browser safari] [--limit <n>|--all] [--dry-run] [--output <folder>] [--json]",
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
        if command == nil || command == "scan" || command == "sync" {
            print("  X scan/sync also accept --profile <directory> and --container <Firefox container>.")
        }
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

    private static func parseCollectionOptions(
        arguments: [String],
        allowDryRun: Bool
    ) throws -> CollectionCommandOptions {
        guard arguments.count >= 2 else {
            throw CLIError.missingArgument(
                "Collection must be `youtube liked`, `youtube watch-later`, `x bookmarks`, `x likes`, `x all`, or `instagram saved`."
            )
        }

        let site = arguments[0].lowercased()
        let collectionToken = arguments[1].lowercased()
        let collections: [BuiltInCollection]
        if ["x", "twitter"].contains(site), ["all", "both"].contains(collectionToken) {
            collections = [.xLikes, .xBookmarks]
        } else if let collection = BuiltInCollection.resolve(
            site: arguments[0],
            collection: arguments[1]
        ) {
            collections = [collection]
        } else {
            throw CLIError.missingArgument(
                "Collection must be `youtube liked`, `youtube watch-later`, `x bookmarks`, `x likes`, `x all`, or `instagram saved`."
            )
        }

        var remaining = Array(arguments.dropFirst(2))
        let all = removeFlag("--all", from: &remaining)
        let dryRun = allowDryRun && removeFlag("--dry-run", from: &remaining)
        let rawBrowser = try removeOption("--browser", from: &remaining) ?? BrowserCookieSource.chrome.rawValue
        guard let browser = try parseBrowser(rawBrowser) else {
            throw CLIError.invalidArgument("A browser cookie source is required for authenticated collections.")
        }
        let profile = try removeOption("--profile", from: &remaining)
        let container = try removeOption("--container", from: &remaining)
        if collections.contains(where: { !["twitter", "instagram"].contains($0.site) }), profile != nil || container != nil {
            throw CLIError.invalidArgument("--profile and --container apply to browser-backed X and Instagram collections only.")
        }
        let rawLimit = try removeOption("--limit", from: &remaining)
        let accountName = try removeOption("--username", from: &remaining)
        let rawMediaTypes = try removeOption("--media-types", from: &remaining)
        let mediaTypes = try parseMediaTypes(rawMediaTypes)
        let output = allowDryRun ? try removeOption("--output", from: &remaining) : nil

        if collections.contains(where: \.requiresAccountName),
           accountName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            throw CLIError.missingArgument("X Likes (including `x all`) requires --username <handle>.")
        }

        if all, rawLimit != nil {
            throw CLIError.invalidArgument("Use either --all or --limit, not both.")
        }
        let limit: Int?
        if all {
            limit = nil
        } else if let rawLimit {
            guard let parsed = Int(rawLimit), parsed > 0 else {
                throw CLIError.invalidArgument("--limit must be a positive integer")
            }
            limit = parsed
        } else {
            limit = 100
        }

        if !remaining.isEmpty {
            throw CLIError.invalidArgument("Unexpected arguments: \(remaining.joined(separator: " "))")
        }

        return CollectionCommandOptions(
            collections: collections,
            browser: browser,
            profile: profile,
            container: container,
            accountName: accountName,
            mediaTypes: mediaTypes,
            limit: limit,
            dryRun: dryRun,
            output: output
        )
    }

    private static func collectionBatchDisplayName(_ collections: [BuiltInCollection]) -> String {
        if collections == [.xLikes, .xBookmarks] || collections == [.xBookmarks, .xLikes] {
            return "X Likes + Bookmarks"
        }
        return collections.map(\.displayName).joined(separator: " + ")
    }

    private static func parseMediaTypes(_ rawValue: String?) throws -> MediaTypeSelection {
        guard let rawValue else {
            return .defaultSelection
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
    let failureKind: String?
    let checkedAt: Date
}

private struct StatusPayload: Codable {
    let dependencies: ClipBoxDependencyStatus
    let historyCount: Int
}

private struct PathsPayload: Codable {
    let downloads: String
    let applicationSupport: String
    let archiveDatabase: String
    let adapters: String
}

private struct CollectionCommandOptions {
    let collections: [BuiltInCollection]
    let browser: BrowserCookieSource
    let profile: String?
    let container: String?
    let accountName: String?
    let mediaTypes: MediaTypeSelection
    let limit: Int?
    let dryRun: Bool
    let output: String?
}
