import AppKit
import ClipBoxCore
import SwiftUI

enum SettingsTab: Hashable { case general, library, sites, tools }

struct SettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.settingsTab) {
            GeneralSettings().tabItem { Label(tr("일반", "General"), systemImage: "gearshape") }.tag(SettingsTab.general)
            LibrarySettings().tabItem { Label(tr("보관함", "Library"), systemImage: "archivebox") }.tag(SettingsTab.library)
            SiteSettings().tabItem { Label(tr("개인 사이트", "Private Sites"), systemImage: "puzzlepiece.extension") }.tag(SettingsTab.sites)
            ToolSettings().tabItem { Label(tr("도구", "Tools"), systemImage: "wrench.and.screwdriver") }.tag(SettingsTab.tools)
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 420)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var app
    @Bindable private var language = LanguageSettings.shared

    var body: some View {
        Form {
            Picker(tr("언어", "Language"), selection: $language.current) {
                ForEach(AppLanguage.allCases) { Text($0.nativeName).tag($0) }
            }
            LabeledContent(tr("저장할 폴더", "Save to")) { FolderButton() }
            Section {
                SignInPicker()
            } footer: {
                Note(tr("브라우저의 로그인을 읽기만 하며, 비밀번호나 쿠키를 저장하지 않습니다.",
                        "ClipBox only reads your browser's sign-in. It never stores passwords or cookies."))
            }
            if let error = app.settingsError { Text(error).foregroundStyle(.red) }
        }
    }
}

private struct LibrarySettings: View {
    @Environment(AppModel.self) private var app
    @State private var status: String?
    @State private var isWorking = false
    @State private var restoresPreferences = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Button(tr("백업 만들기…", "Create Backup…"), action: createBackup)
                    Button(tr("백업 복원…", "Restore Backup…"), action: restoreBackup)
                }
                Toggle(tr("복원할 때 설정도 되돌리기", "Also restore settings"), isOn: $restoresPreferences)
            } header: {
                Text(tr("백업", "Backup"))
            } footer: {
                Note(tr("백업에는 받은 기록만 들어가고 미디어 파일은 들어가지 않습니다. 복원하면 지금 기록에 합쳐집니다.",
                        "A backup holds your history, not the media files. Restoring adds to your current history."))
            }
            Section(tr("기록 파일", "History Files")) {
                HStack {
                    Menu(tr("내보내기", "Export")) {
                        Button("Excel…") { export(.xlsx) }
                        Button("CSV…") { export(.csv) }
                        Button("JSONL…") { export(.jsonl) }
                    }
                    .fixedSize()
                    Button(tr("CSV·JSONL 가져오기…", "Import CSV or JSONL…"), action: importHistory)
                }
            }
            if isWorking { ProgressView().controlSize(.small) }
            if let status { Text(status).textSelection(.enabled) }
        }
        .disabled(isWorking)
    }

    private func createBackup() {
        guard let file = Panels.saveFile(named: "ClipBox", type: Panels.backup) else { return }
        run {
            let result = try await BackupService(archive: app.archive).createBackup(at: file)
            return tr("기록 \(result.recordCount)개를 백업했습니다.", "Backed up \(result.recordCount) records.")
        }
    }

    private func restoreBackup() {
        guard let file = Panels.chooseFile([Panels.backup]) else { return }
        run {
            let result = try await BackupService(archive: app.archive)
                .restoreBackup(from: file, restorePreferences: restoresPreferences)
            if result.preferencesRestored { app.reloadPreferences() }
            return added(result.recordsAdded, total: result.finalRecordCount)
        }
    }

    private func export(_ format: HistoryExchangeFormat) {
        guard let file = Panels.saveFile(named: "ClipBox History", type: Panels.type(format)) else { return }
        run {
            let result = try await HistoryExchangeService(archive: app.archive).export(to: file, format: format)
            return tr("기록 \(result.recordCount)개를 내보냈습니다.", "Exported \(result.recordCount) records.")
        }
    }

    private func importHistory() {
        guard let file = Panels.chooseFile([.commaSeparatedText, Panels.jsonl]) else { return }
        run {
            let result = try await HistoryExchangeService(archive: app.archive).importHistory(from: file)
            return added(result.recordsAdded, total: result.finalRecordCount)
        }
    }

    private func added(_ count: Int, total: Int) -> String {
        tr("기록 \(count)개를 추가했습니다. 모두 \(total)개입니다.", "Added \(count) records. You now have \(total).")
    }

    private func run(_ work: @escaping @MainActor () async throws -> String) {
        isWorking = true
        Task {
            do { status = try await work() } catch { status = UserMessage(error).text }
            await app.refreshHistory()
            isWorking = false
        }
    }
}

private struct SiteSettings: View {
    @Environment(AppModel.self) private var app
    @State private var newID = ""
    @State private var status: String?
    @State private var isWorking = false

    var body: some View {
        Form {
            Section {
                ForEach(app.adapters) { adapter in
                    LabeledContent(adapter.displayName) {
                        Button(tr("점검", "Check")) { check(adapter.id) }
                        Button(tr("폴더 열기", "Open Folder")) { open(adapter.id) }
                    }
                }
                HStack {
                    TextField(tr("새 연결 이름", "New connection name"), text: $newID, prompt: Text("my-site"))
                    Button(tr("만들기", "Create"), action: create).disabled(newID.isEmpty)
                }
            } footer: {
                Note(tr("직접 만든 스크립트로 다른 사이트를 연결합니다. 만들면 시작용 파일이 든 폴더가 열리고, 이 파일은 이 Mac에만 있습니다.",
                        "Connect other sites with your own script. Creating one opens a folder with starter files that stay on this Mac."))
            }
            if isWorking { ProgressView().controlSize(.small) }
            if let status { Text(status).textSelection(.enabled) }
        }
        .disabled(isWorking)
        .task { await app.refreshAdapters() }
    }

    private func create() {
        let id = newID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        run {
            let folder = try await app.adapterManager.initialize(id: id)
            newID = ""
            NSWorkspace.shared.open(folder)
            return nil
        }
    }

    private func check(_ id: String) {
        run {
            let result = try await app.adapterManager.doctor(id: id, journal: IssueJournal())
            return result.message ?? (result.ok ? tr("정상입니다.", "Working.") : tr("문제가 있습니다.", "Not working."))
        }
    }

    private func open(_ id: String) {
        run {
            NSWorkspace.shared.open(try await app.adapterManager.directory(id: id))
            return nil
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> String?) {
        isWorking = true
        Task {
            do { status = try await work() } catch { status = UserMessage(error).text }
            await app.refreshAdapters()
            isWorking = false
        }
    }
}

private struct ToolSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            Section {
                if let tools = app.tools {
                    ForEach(tools.all) { tool in
                        LabeledContent {
                            Text(tool.isAvailable ? tool.version ?? tr("설치됨", "Installed") : tr("없음", "Missing"))
                                .foregroundStyle(tool.isAvailable ? Color.secondary : Color.red)
                        } label: {
                            Text(tool.name)
                            Text(purpose(tool.name))
                        }
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            } footer: {
                Button(tr("다시 확인", "Check Again")) { Task { await app.refreshTools() } }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let missing = app.tools?.missing, !missing.isEmpty {
                let command = "brew install " + missing.map(\.name).joined(separator: " ")
                LabeledContent(tr("터미널에서 설치", "Install in Terminal")) {
                    Text(command).monospaced().textSelection(.enabled)
                    Button(tr("복사", "Copy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                    }
                }
            }
        }
        .task { await app.refreshTools() }
    }

    private func purpose(_ name: String) -> String {
        switch name {
        case "yt-dlp": tr("동영상 받기", "Downloads videos")
        case "ffmpeg": tr("영상과 소리 합치기", "Joins video and audio")
        case "gallery-dl": tr("X와 Instagram 읽기", "Reads X and Instagram")
        case "deno": tr("YouTube 재생 정보 풀기", "Unlocks YouTube formats")
        default: ""
        }
    }
}
