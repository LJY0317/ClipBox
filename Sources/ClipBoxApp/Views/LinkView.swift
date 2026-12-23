import AppKit
import ClipBoxCore
import SwiftUI

struct LinkView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: LinkModel
    @FocusState private var addressFocused: Bool

    var body: some View {
        results
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        TextField(tr("링크", "Link"), text: $model.address,
                                  prompt: Text(tr("게시물이나 동영상 주소를 붙여넣으세요", "Paste a post or video address")))
                            .textFieldStyle(.roundedBorder).labelsHidden()
                            .focused($addressFocused)
                            .disabled(model.isBusy)
                            .onSubmit { model.read() }
                        Button(tr("받기", "Get")) { model.read() }
                            .buttonStyle(.borderedProminent).disabled(!model.canRead)
                    }
                    .controlSize(.large)
                    HStack {
                        Toggle(tr("브라우저 로그인 사용", "Use browser sign-in"), isOn: $model.usesSignIn)
                        if model.usesSignIn { SignInPicker().labelsHidden().fixedSize() }
                    }
                    .disabled(model.isBusy)
                    if let message = model.message {
                        MessageBanner(message: message, useSignIn: { model.read(signIn: true) })
                    }
                }
                .padding(16)
            }
            .safeAreaBar(edge: .bottom, spacing: 0) { bar }
        .navigationTitle(tr("링크로 받기", "From a Link"))
        .onAppear { addressFocused = true }
    }

    @ViewBuilder private var results: some View {
        if model.assets.isEmpty {
            ContentUnavailableView {
                Label(tr("링크 하나로 저장", "Save From a Link"), systemImage: "link")
            } description: {
                Text(tr("항목이 하나면 바로 받고, 여러 개면 고를 수 있습니다. 링크를 이 창에 끌어다 놓아도 됩니다.",
                        "A single item downloads right away; with several you can choose. You can also drop a link here."))
            }
        } else {
            List(model.assets) { asset in
                Toggle(isOn: Binding(get: { model.selection.contains(asset.id) }, set: { _ in model.toggle(asset) })) {
                    MediaRow(title: asset.media.title, detail: [asset.media.creator, size(asset.media)],
                             thumbnail: asset.media.thumbnailURL, type: asset.mediaType, isSaved: model.isSaved(asset))
                }
                .disabled(model.isBusy)
            }
        }
    }

    private var bar: some View {
        ActionBar {
            switch model.activity {
            case .reading:
                ProgressView(tr("링크를 읽는 중…", "Reading the link…")).progressViewStyle(.linear).frame(maxWidth: 260)
            case .downloading(let number, let count):
                ProgressView(value: model.transfer?.fraction) { Text(downloadLabel(number, count)) }
                    .frame(maxWidth: 320)
            case .idle:
                if let summary = model.summary { Text(summary).foregroundStyle(.secondary) }
            }
        } actions: {
            if model.isBusy {
                Button(tr("중지", "Stop"), role: .cancel) { model.stop() }
            } else {
                if let file = model.lastSavedFile {
                    Button(tr("Finder에서 보기", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
                if !model.chosen.isEmpty {
                    Button(tr("\(model.chosen.count)개 받기", "Download \(model.chosen.count)")) { model.download() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func downloadLabel(_ number: Int, _ count: Int) -> String {
        let position = count > 1 ? " (\(number)/\(count))" : ""
        if model.transfer?.phase == .processing { return tr("마무리하는 중…", "Finishing…") + position }
        let percent = model.transfer?.fraction.map { " \(Int($0 * 100))%" } ?? ""
        return tr("받는 중", "Downloading") + percent + position
    }

    private func size(_ media: MediaMetadata) -> String? {
        guard let width = media.width, let height = media.height else { return nil }
        return "\(width)×\(height)"
    }
}
