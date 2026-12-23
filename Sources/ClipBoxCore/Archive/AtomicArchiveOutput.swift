import Darwin
import Foundation

/// The old destination remains intact until a new archive has been written
/// successfully to a private sibling directory. rename is atomic on one volume.
enum AtomicArchiveOutput {
    static func write(to destination: URL, isolation: isolated (any Actor)? = #isolation,
                      create: (URL) async throws -> Void) async throws {
        let fm = FileManager.default
        let directory = destination.deletingLastPathComponent()
            .appendingPathComponent(".clipbox-output-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let staged = directory.appendingPathComponent("archive")
        try await create(staged)
        let attributes = try fm.attributesOfItem(atPath: staged.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.int64Value ?? 0 > 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        // A successful packaging exit alone is not enough to replace a
        // user's previous backup: verify the staged ZIP container first.
        let validation = try await ProcessRunner.run(
            executable: URL(fileURLWithPath: "/usr/bin/unzip"),
            arguments: ["-tqq", staged.path], timeout: 300
        )
        guard validation.exitCode == 0 else { throw CocoaError(.fileWriteUnknown) }
        guard rename(staged.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
