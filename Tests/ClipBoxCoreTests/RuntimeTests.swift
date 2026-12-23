import XCTest
@testable import ClipBoxCore

final class RuntimeTests: XCTestCase {
    /// An app opened from Finder has a PATH without Homebrew, where ffmpeg and deno live.
    func testChildProcessesInheritTheEnvironmentAndCanFindTheTools() async throws {
        let finder = ["PATH": "/usr/bin:/bin", "HOME": "/Users/example", "LANG": "ko_KR.UTF-8"]
        let environment = ExternalTool.childEnvironment(adding: ["EXTRA": "1"], base: finder)
        XCTAssertEqual(environment["HOME"], "/Users/example")
        XCTAssertEqual(environment["LANG"], "ko_KR.UTF-8")
        XCTAssertEqual(environment["EXTRA"], "1")
        let path = environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        XCTAssertEqual(path.prefix(2), ["/usr/bin", "/bin"])
        XCTAssertTrue(path.contains("/opt/homebrew/bin") && path.contains("/usr/local/bin"))

        let result = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: [], timeout: 10)
        XCTAssertTrue(result.stdout.contains("HOME="))
    }

    func testEngineProgressLinesAreRead() {
        XCTAssertEqual(YtDlpClient.progress(#"CLIPBOX_PROGRESS {"downloaded_bytes":25,"total_bytes_estimate":100.0}"#),
                       TransferProgress(phase: .receiving, fraction: 0.25, receivedBytes: 25))
        XCTAssertEqual(YtDlpClient.progress(#"CLIPBOX_PROCESS {"postprocessor":"Merger"}"#)?.phase, .processing)
        XCTAssertNil(YtDlpClient.progress("[download] unrelated line"))
    }

    func testChangingOneSettingKeepsTheOthersAndReadsEarlierFiles() throws {
        let directory = try makeTemporaryDirectory()
        let previous = ProcessInfo.processInfo.environment["CLIPBOX_DATA_DIR"]
        setenv("CLIPBOX_DATA_DIR", directory.path, 1)
        addTeardownBlock { if let previous { setenv("CLIPBOX_DATA_DIR", previous, 1) } else { unsetenv("CLIPBOX_DATA_DIR") } }

        try ClipBoxPaths.ensureApplicationSupportDirectories()
        try Data(#"{"xAccountHandle":"ExampleUser","collectionScanLimit":250,"collectionSource":"xCollections"}"#.utf8)
            .write(to: ClipBoxPaths.preferencesFileURL)
        try ClipBoxPreferencesStore.update { $0.outputDirectoryPath = "/Volumes/Example" }
        let loaded = try ClipBoxPreferencesStore.load()
        XCTAssertEqual(loaded.outputDirectoryPath, "/Volumes/Example")
        XCTAssertEqual(loaded.xHandle, "ExampleUser")
        XCTAssertEqual(loaded.scanLimit, 250)
    }

    func testProcessDrainsBothPipesAndFeedsInput() async throws {
        let noisy = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/usr/bin/awk"), arguments: [
            "BEGIN { for (i=0;i<20000;i++) { print \"out\"; print \"err\" > \"/dev/stderr\" } }",
        ], timeout: 10)
        XCTAssertEqual(noisy.stdout.utf8.count, 80000)
        XCTAssertEqual(noisy.stderr.utf8.count, 80000)
        let input = Data(repeating: 65, count: 200_000)
        let echoed = try await ProcessRunner.run(
            executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], standardInput: input, timeout: 10
        )
        XCTAssertEqual(echoed.stdout.utf8.count, input.count)
    }

    func testProcessStopsOnTimeoutAndCancellation() async throws {
        let sleep = URL(fileURLWithPath: "/bin/sleep")
        do {
            _ = try await ProcessRunner.run(executable: sleep, arguments: ["20"], timeout: 0.1)
            XCTFail("Expected a timeout")
        } catch ProcessRunnerError.timedOut {}
        let task = Task { try await ProcessRunner.run(executable: sleep, arguments: ["20"], timeout: nil) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }
}
