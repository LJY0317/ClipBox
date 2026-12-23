import AppKit
import ClipBoxCore
import SwiftUI

struct CollectionView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: CollectionModel
    @State private var confirmsEverything = false

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    CollectionOptions(model: model).disabled(model.isBusy)
                    if let message = model.message {
                        MessageBanner(message: message, signInPage: model.source.signInPage)
                    }
                    if let status = model.signInStatus {
                        Label(status, systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .safeAreaBar(edge: .bottom, spacing: 0) { bar }
        .navigationTitle(model.source.name)
        .confirmationDialog(tr("전체를 받을까요?", "Download everything?"), isPresented: $confirmsEverything) {
            Button(tr("전체 받기", "Download Everything")) { model.downloadEverything() }
        } message: {
            Text(tr("처음부터 끝까지 읽으며 아직 없는 항목을 모두 받습니다. 항목이 많으면 몇 시간이 걸릴 수 있고, 언제든 중지할 수 있습니다.",
                    "ClipBox reads the whole collection and downloads everything you don't have. This can take hours; you can stop at any time."))
        }
    }

    @ViewBuilder private var content: some View {
        if let result = model.result {
            SyncSummary(model: model, result: result)
        } else if let preview = model.current {
            items(preview)
        } else {
            ContentUnavailableView {
                Label(tr("새 항목을 확인하세요", "Check for New Items"), systemImage: model.source.symbol)
            } description: {
                Text(tr("목록을 먼저 보여 주고, 받기를 눌러야 다운로드합니다.", "You see the list first; nothing downloads until you choose to."))
            }
        }
    }

    private func items(_ preview: CollectionPreview) -> some View {
        List {
            ForEach(model.visibleItems) { item in
                MediaRow(title: item.item.title, detail: detail(item), thumbnail: item.item.thumbnailURL,
                         type: item.item.mediaType, isSaved: item.alreadyDownloaded)
                    .contextMenu {
                        if let url = URL(string: item.item.sourceURL) {
                            Link(tr("원본 열기", "Open Original"), destination: url)
                        }
                    }
            }
            ForEach(model.moreCollections) { collection in
                Button(tr("\(collection.name) 더 불러오기", "Load More \(collection.name)")) { model.loadMore(collection) }
                    .disabled(model.isBusy)
            }
        }
        .overlay {
            if model.visibleItems.isEmpty {
                ContentUnavailableView(
                    !model.search.isEmpty ? tr("찾은 항목이 없습니다", "No Matches")
                        : model.showsOnlyNew ? tr("새 항목이 없습니다", "Nothing New") : tr("항목이 없습니다", "No Items"),
                    systemImage: model.search.isEmpty ? "checkmark.circle" : "magnifyingglass",
                    description: Text(tr("확인한 \(preview.result.uniqueMediaCount)개 안에서 찾았습니다.",
                                         "Looked through the \(preview.result.uniqueMediaCount) items checked."))
                )
                .allowsHitTesting(false)
            }
        }
        .searchable(text: $model.search, prompt: tr("제목, 작성자, 게시물 주소", "Title, creator or post address"))
        .toolbar {
            Toggle(tr("새 항목만 보기", "Only New"), systemImage: "line.3.horizontal.decrease.circle", isOn: $model.showsOnlyNew)
                .help(tr("이미 저장한 항목 숨기기", "Hide items you already saved"))
        }
    }

    private var bar: some View {
        ActionBar {
            switch model.activity {
            case .checking: ProgressView(tr("확인하는 중…", "Checking…")).progressViewStyle(.linear).frame(maxWidth: 260)
            case .loadingMore: ProgressView(tr("더 불러오는 중…", "Loading more…")).progressViewStyle(.linear).frame(maxWidth: 260)
            case .downloading: downloadProgress
            case .idle:
                if let result = model.current?.result {
                    Text(tr("\(result.uniqueMediaCount)개 확인 · 새 항목 \(result.unarchivedCount)개",
                            "\(result.uniqueMediaCount) checked · \(result.unarchivedCount) new")).foregroundStyle(.secondary)
                }
            }
        } actions: {
            if model.isBusy {
                Button(tr("중지", "Stop"), role: .cancel) { model.stop() }
            } else {
                Button(tr("전체 받기…", "Download Everything…")) { confirmsEverything = true }
                    .disabled(!model.canCheck)
                if let count = model.current?.result.unarchivedCount, count > 0 {
                    Button(tr("다시 확인", "Check Again")) { model.check() }
                    Button(tr("새 항목 \(count)개 받기", "Download \(count) New")) { model.downloadNew() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(tr("새 항목 확인", "Check for New")) { model.check() }
                        .buttonStyle(.borderedProminent).disabled(!model.canCheck)
                }
            }
        }
    }

    private var downloadProgress: some View {
        let progress = model.progress
        let done = progress?.completed ?? 0
        let count = progress?.total.map { "\(done)/\($0)" } ?? "\(done)"
        return ProgressView(value: progress?.total.map { Double(done) / Double(max($0, 1)) }) {
            Text(progress?.stage == .downloading
                 ? tr("\(count) · 저장 \(progress?.downloaded ?? 0)개", "\(count) · \(progress?.downloaded ?? 0) saved")
                 : tr("목록을 읽는 중…", "Reading the list…"))
        } currentValueLabel: {
            Text(progress?.currentTitle ?? " ").lineLimit(1)
        }
        .frame(maxWidth: 360)
    }

    private func detail(_ item: ScanItem) -> [String?] {
        let names = model.source.collections.count > 1
            ? model.source.collections.filter { item.collections.contains($0.rawValue) }.map(\.name).joined(separator: ", ") : ""
        return [item.item.creator, names.isEmpty ? nil : names, item.item.publishedAt.map { String($0.prefix(10)) }]
    }
}

private struct CollectionOptions: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: CollectionModel
    @State private var handle = ""

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                label(tr("모음", "Collection"))
                collections
            }
            GridRow {
                label(tr("로그인", "Sign-in"))
                HStack {
                    SignInPicker().labelsHidden().fixedSize()
                    if model.source == .x {
                        TextField(tr("X 아이디", "X handle"), text: $handle, prompt: Text("@handle"))
                            .frame(width: 150)
                            .onAppear { handle = app.preferences.xHandle ?? "" }
                            .onChange(of: app.preferences.xHandle) { handle = app.preferences.xHandle ?? "" }
                            .onSubmit(storeHandle)
                            .onChange(of: handle) { storeHandle() }
                        Button(tr("로그인 확인", "Check Sign-In")) { model.checkSignIn() }
                    }
                }
            }
            if model.source == .x {
                GridRow {
                    label(tr("종류", "Types"))
                    HStack { ForEach(MediaAssetType.allCases) { Toggle($0.name, isOn: type($0)) } }
                }
            }
            if model.usesLimit {
                GridRow {
                    label(tr("범위", "Range"))
                    Picker(tr("범위", "Range"), selection: Binding(
                        get: { app.preferences.scanLimit ?? 100 }, set: { value in app.update { $0.scanLimit = value } }
                    )) {
                        ForEach(limits, id: \.self) { Text(tr("최근 \($0)개", "Newest \($0)")).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
        }
        if model.needsHandle, BuiltInCollection.normalizedAccountName(app.preferences.xHandle) == nil {
            Text(tr("좋아요를 읽으려면 X 아이디가 필요합니다. ‘로그인 확인’을 누르면 자동으로 채워집니다.",
                    "Likes need your X handle. “Check Sign-In” fills it in for you."))
                .font(.caption).foregroundStyle(.secondary)
        }
        if let issues = app.signIns?.issues, !issues.isEmpty {
            DisclosureGroup(tr("찾지 못한 브라우저 로그인이 있습니다", "Some browser sign-ins couldn't be found")) {
                ForEach(issues) { Text($0.message).frame(maxWidth: .infinity, alignment: .leading) }
                Button(tr("다시 찾기", "Look Again")) { Task { await app.findSignIns(refresh: true) } }
            }
            .font(.caption)
        }
    }

    @ViewBuilder private var collections: some View {
        if case .adapter(let manifest) = model.source {
            Picker(tr("모음", "Collection"), selection: $model.adapterCollection) {
                ForEach(manifest.collections) { Text($0.displayName).tag($0.id) }
            }
            .labelsHidden().fixedSize()
        } else {
            HStack {
                ForEach(model.source.collections) { collection in
                    if model.source.collections.count == 1 { Text(collection.name) }
                    else {
                        Toggle(collection.name, isOn: Binding(
                            get: { model.enabledCollections.contains(collection) },
                            set: { if $0 { model.enabledCollections.insert(collection) } else { model.enabledCollections.remove(collection) } }
                        ))
                    }
                }
            }
        }
    }

    private var limits: [Int] { Array(Set([50, 100, 500, 1000, app.preferences.scanLimit ?? 100])).sorted() }

    private func label(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }

    private func type(_ type: MediaAssetType) -> Binding<Bool> {
        Binding(get: { (app.preferences.mediaTypes ?? .all).contains(type) }, set: { enabled in
            app.update {
                var types = $0.mediaTypes ?? .all
                types.set(type, enabled: enabled)
                $0.mediaTypes = types
            }
        })
    }

    private func storeHandle() {
        let value = BuiltInCollection.normalizedAccountName(handle)
        guard value != app.preferences.xHandle, value != nil || handle.isEmpty else { return }
        app.update { $0.xHandle = value }
    }
}

private struct SyncSummary: View {
    @Environment(AppModel.self) private var app
    let model: CollectionModel
    let result: SyncResult

    var body: some View {
        List {
            Section {
                LabeledContent(tr("새로 저장", "Saved"), value: result.downloaded, format: .number)
                LabeledContent(tr("이미 있던 항목", "Already had"), value: result.skippedAlreadyArchived, format: .number)
                if result.failed > 0 { LabeledContent(tr("실패", "Failed"), value: result.failed, format: .number) }
                if result.remaining > 0 { LabeledContent(tr("남은 항목", "Remaining"), value: result.remaining, format: .number) }
            } header: {
                HStack {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Spacer()
                    if result.downloaded > 0 {
                        Button(tr("폴더 열기", "Open Folder")) { NSWorkspace.shared.open(app.outputDirectory) }
                    }
                }
            } footer: {
                if let reason = result.stoppedReason, !result.cancelled { Text(reason) }
            }
            if !result.failures.isEmpty {
                Section {
                    ForEach(result.failures) { failure in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(failure.title ?? failure.mediaID).lineLimit(1)
                            Text(failure.error).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                        }
                        .contextMenu {
                            if let url = URL(string: failure.sourceURL) {
                                Link(tr("원본 열기", "Open Original"), destination: url)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(tr("받지 못한 항목", "Not Downloaded"))
                        Spacer()
                        Button(tr("실패한 항목 다시 받기", "Retry Failed")) { model.retryFailures() }.disabled(model.isBusy)
                    }
                }
            }
        }
    }

    private var title: String {
        if result.cancelled { return tr("중지했습니다", "Stopped") }
        return result.isComplete ? tr("완료했습니다", "Done") : tr("일부를 받지 못했습니다", "Some Items Weren't Downloaded")
    }
}
