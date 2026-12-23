import Foundation

/// Settings shared by the app and the CLI. The stored key names predate the current property
/// names; they stay as they are so existing files and backups keep loading.
public struct ClipBoxPreferences: Codable, Equatable, Sendable {
    public var outputDirectoryPath: String?
    /// The signed-in browser used for every site.
    public var browserSession: BrowserSession?
    public var xHandle: String?
    public var xCollections: [BuiltInCollection]?
    public var mediaTypes: MediaTypeSelection?
    public var scanLimit: Int?

    private enum CodingKeys: String, CodingKey {
        case outputDirectoryPath
        case browserSession = "xBrowserSession"
        case xHandle = "xAccountHandle"
        case xCollections = "enabledXCollections"
        case mediaTypes = "collectionMediaTypes"
        case scanLimit = "collectionScanLimit"
    }

    public init() {}

    public var resolvedOutputDirectory: URL {
        guard let outputDirectoryPath, !outputDirectoryPath.isEmpty else {
            return ClipBoxPaths.defaultDownloadDirectory
        }
        return URL(fileURLWithPath: outputDirectoryPath, isDirectory: true)
    }
}

public enum ClipBoxPreferencesStore {
    public static func load() throws -> ClipBoxPreferences {
        let url = ClipBoxPaths.preferencesFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return ClipBoxPreferences() }
        return try JSONDecoder().decode(ClipBoxPreferences.self, from: Data(contentsOf: url))
    }

    /// Changes individual settings without disturbing the others.
    @discardableResult
    public static func update(_ change: (inout ClipBoxPreferences) -> Void) throws -> ClipBoxPreferences {
        var preferences = try load()
        change(&preferences)
        try save(preferences)
        return preferences
    }

    static func save(_ preferences: ClipBoxPreferences) throws {
        try ClipBoxPaths.ensureApplicationSupportDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let url = ClipBoxPaths.preferencesFileURL
        try encoder.encode(preferences).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
