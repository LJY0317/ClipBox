import AppKit
import ClipBoxCore
import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""
    @State private var selection: ArchiveRecord.ID?

    private var records: [ArchiveRecord] {
        guard !search.isEmpty else { return app.savedRecords }
        return app.savedRecords.filter { record in
            [record.title, record.creator, record.sourceURL, record.site]
                .contains { $0?.localizedCaseInsensitiveContains(search) == true }
        }
    }

    var body: some View {
        Table(records, selection: $selection) {
            TableColumn(tr("제목", "Title")) { Text($0.title ?? $0.mediaID).lineLimit(1) }
            TableColumn(tr("작성자", "Creator")) { Text($0.creator ?? "—").lineLimit(1) }.width(min: 80, ideal: 140)
            TableColumn(tr("사이트", "Site")) { Text(siteName($0.site)) }.width(min: 60, ideal: 90)
            TableColumn(tr("저장한 날", "Saved")) { Text(date($0)).monospacedDigit() }.width(min: 90, ideal: 110)
        }
        .contextMenu(forSelectionType: ArchiveRecord.ID.self) { ids in
            if let record = record(ids) {
                Button(tr("Finder에서 보기", "Show in Finder")) { reveal(record) }.disabled(file(record) == nil)
                if let url = record.sourceURL.flatMap(URL.init) {
                    Link(tr("원본 열기", "Open Original"), destination: url)
                }
            }
        } primaryAction: { ids in
            if let record = record(ids) { reveal(record) }
        }
        .overlay {
            if records.isEmpty {
                ContentUnavailableView(
                    search.isEmpty ? tr("아직 저장한 항목이 없습니다", "Nothing Saved Yet") : tr("찾은 항목이 없습니다", "No Matches"),
                    systemImage: "archivebox",
                    description: Text(tr("파일을 옮기거나 지워도 기록은 남아 같은 항목을 다시 받지 않습니다.",
                                         "Records stay even if you move or delete a file, so nothing downloads twice."))
                )
            }
        }
        .searchable(text: $search, prompt: tr("보관함 검색", "Search Library"))
        .navigationTitle(tr("보관함", "Library"))
        .task { await app.refreshHistory() }
    }

    private func record(_ ids: Set<ArchiveRecord.ID>) -> ArchiveRecord? {
        ids.first.flatMap { id in records.first { $0.id == id } }
    }

    private func file(_ record: ArchiveRecord) -> URL? {
        guard let path = record.outputPath, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    private func reveal(_ record: ArchiveRecord) {
        if let file = file(record) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }

    private func date(_ record: ArchiveRecord) -> String {
        let stored = record.downloadedAt ?? record.firstSeenAt
        guard let date = try? Date(stored, strategy: .iso8601) else { return stored }
        return date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).locale(LanguageSettings.shared.current.locale))
    }

    private func siteName(_ site: String) -> String {
        switch site {
        case "twitter": "X"
        case "youtube": "YouTube"
        case "instagram": "Instagram"
        default: app.adapters.first { "custom:" + $0.id == site }?.displayName ?? site
        }
    }
}
