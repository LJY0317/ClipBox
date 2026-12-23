import Foundation

/// Command-line programs ClipBox runs. Everything that needs to know where a tool lives,
/// or what a child process may find on its PATH, goes through this type.
public enum ExternalTool: String, CaseIterable, Sendable {
    case ytDlp = "yt-dlp"
    case ffmpeg
    case galleryDl = "gallery-dl"
    case deno
    case curl

    var overrideVariable: String {
        switch self {
        case .ytDlp: "CLIPBOX_YTDLP_PATH"
        case .ffmpeg: "CLIPBOX_FFMPEG_PATH"
        case .galleryDl: "CLIPBOX_GALLERYDL_PATH"
        case .deno: "CLIPBOX_DENO_PATH"
        case .curl: "CLIPBOX_CURL_PATH"
        }
    }

    /// Package-manager locations that apps started from Finder do not have on PATH.
    private static let standardDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    static func searchDirectories(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let inherited = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        return (inherited + standardDirectories).filter { seen.insert($0).inserted }
    }

    public func locate(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        var candidates = Self.searchDirectories(environment: environment).map { $0 + "/" + rawValue }
        if let override = environment[overrideVariable]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            candidates.insert(NSString(string: override).expandingTildeInPath, at: 0)
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    /// The environment every child process receives: ClipBox's own, with a PATH on which the
    /// tools can find each other (yt-dlp starts ffmpeg and a JavaScript runtime by name).
    static func childEnvironment(
        adding extra: [String: String] = [:],
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var environment = base.merging(extra) { _, new in new }
        environment["PATH"] = searchDirectories(environment: base).joined(separator: ":")
        return environment
    }
}

public struct ExternalToolStatus: Codable, Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let path: String?
    public let version: String?

    public var isAvailable: Bool { path != nil }

    static func check(_ tool: ExternalTool) async -> ExternalToolStatus {
        guard let executable = tool.locate() else {
            return ExternalToolStatus(name: tool.rawValue, path: nil, version: nil)
        }
        let result = try? await ProcessRunner.run(
            executable: executable,
            arguments: [tool == .ffmpeg ? "-version" : "--version"],
            timeout: 20
        )
        // Tools print their name, build or copyright around the number.
        let version = result?.stdout.firstMatch(of: /\d+(\.\d+)+/).map { String($0.output.0) }
        return ExternalToolStatus(name: tool.rawValue, path: executable.path, version: version)
    }
}

public struct ToolReport: Codable, Equatable, Sendable {
    public let ytDlp: ExternalToolStatus
    public let ffmpeg: ExternalToolStatus
    public let galleryDl: ExternalToolStatus
    public let deno: ExternalToolStatus

    public var all: [ExternalToolStatus] { [ytDlp, ffmpeg, galleryDl, deno] }
    public var missing: [ExternalToolStatus] { all.filter { !$0.isAvailable } }

    public static func current() async -> ToolReport {
        async let ytDlp = ExternalToolStatus.check(.ytDlp)
        async let ffmpeg = ExternalToolStatus.check(.ffmpeg)
        async let galleryDl = ExternalToolStatus.check(.galleryDl)
        async let deno = ExternalToolStatus.check(.deno)
        return await ToolReport(ytDlp: ytDlp, ffmpeg: ffmpeg, galleryDl: galleryDl, deno: deno)
    }
}
