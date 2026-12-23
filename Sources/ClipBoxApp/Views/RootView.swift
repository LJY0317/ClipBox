import SwiftUI

enum Screen: Hashable {
    case link
    case source(Source)
    case library
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @State private var screen: Screen? = .link

    var body: some View {
        NavigationSplitView {
            List(selection: $screen) {
                Label(tr("링크로 받기", "From a Link"), systemImage: "link").tag(Screen.link)
                Section(tr("저장한 항목", "Saved Items")) {
                    ForEach(Source.builtIn + app.adapters.map(Source.adapter)) { source in
                        Label(source.name, systemImage: source.symbol).tag(Screen.source(source))
                    }
                }
                Section(tr("이 Mac", "On This Mac")) {
                    Label(tr("보관함", "Library"), systemImage: "archivebox")
                        .badge(app.savedRecords.count).tag(Screen.library)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            detail
        }
        .task {
            await app.refreshHistory()
            await app.refreshAdapters()
            await app.refreshTools()
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { !$0.isFileURL }), !app.link.isBusy else { return false }
            screen = .link
            app.link.open(url.absoluteString)
            return true
        }
    }

    @ViewBuilder private var detail: some View {
        switch screen ?? .link {
        case .link:
            LinkView(model: app.link)
        case .library:
            LibraryView()
        case .source(let source):
            if let model = app.model(for: source) { CollectionView(model: model).id(source) }
        }
    }
}

struct LaunchFailureView: View {
    let message: UserMessage

    var body: some View {
        ContentUnavailableView(tr("보관함을 열 수 없습니다", "Couldn't Open the Library"),
                               systemImage: "archivebox", description: Text(message.text))
    }
}
