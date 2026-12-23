import AppKit
import ClipBoxCore
import UniformTypeIdentifiers

@MainActor
enum Panels {
    static let backup = UTType(filenameExtension: "clipboxbackup") ?? .data
    static let jsonl = UTType(filenameExtension: "jsonl") ?? .json

    static func chooseFolder(startingAt directory: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = directory
        panel.prompt = tr("선택", "Choose")
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseFile(_ types: [UTType]) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func saveFile(named name: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        let date = Date().formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = "\(name) \(date).\(type.preferredFilenameExtension ?? "")"
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func type(_ format: HistoryExchangeFormat) -> UTType {
        switch format {
        case .csv: .commaSeparatedText
        case .jsonl: jsonl
        case .xlsx: UTType(filenameExtension: "xlsx") ?? .data
        }
    }
}
