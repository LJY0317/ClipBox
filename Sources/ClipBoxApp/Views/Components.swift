import AppKit
import ClipBoxCore
import SwiftUI

extension MediaAssetType {
    var symbol: String {
        switch self {
        case .video: "film"
        case .photo: "photo"
        case .animated: "square.stack.3d.forward.dottedline"
        }
    }

    @MainActor var name: String {
        switch self {
        case .video: tr("동영상", "Videos")
        case .photo: tr("사진", "Photos")
        case .animated: tr("움직이는 이미지", "Animated")
        }
    }
}

extension BuiltInCollection {
    @MainActor var name: String {
        switch self {
        case .xBookmarks: tr("북마크", "Bookmarks")
        case .xLikes: tr("좋아요", "Likes")
        case .instagramSaved: tr("저장한 동영상", "Saved videos")
        case .youtubeLiked: tr("좋아요 표시한 동영상", "Liked videos")
        case .youtubeWatchLater: tr("나중에 볼 동영상", "Watch Later")
        }
    }
}

struct Thumbnail: View {
    /// Thumbnails show what the user saved, so they are fetched without cookies and never reach the disk.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = URLCache(memoryCapacity: 64 << 20, diskCapacity: 0)
        return URLSession(configuration: configuration)
    }()

    let address: String?
    let type: MediaAssetType

    var body: some View {
        AsyncImage(url: address.flatMap(URL.init)) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Image(systemName: type.symbol).font(.title3).foregroundStyle(.tertiary)
        }
        .asyncImageURLSession(Self.session)
        .frame(width: 72, height: 48)
        .background(.quaternary)
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityHidden(true)
    }
}

/// One piece of media, looking the same wherever it is listed.
struct MediaRow: View {
    let title: String?
    let detail: [String?]
    let thumbnail: String?
    let type: MediaAssetType
    let isSaved: Bool

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(address: thumbnail, type: type)
            VStack(alignment: .leading, spacing: 3) {
                Text(title ?? tr("제목 없음", "Untitled")).lineLimit(2)
                Label(detail.compactMap { $0 }.joined(separator: " · "), systemImage: type.symbol)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if isSaved {
                Label(tr("저장됨", "Saved"), systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

/// A problem and the one step that helps.
struct MessageBanner: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings
    let message: UserMessage
    var useSignIn: (() -> Void)?
    var signInPage: URL?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Label(message.text, systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer()
            remedy
        }
        .padding(12)
        .background(.yellow.opacity(0.12), in: .rect(cornerRadius: 8))
    }

    @ViewBuilder private var remedy: some View {
        switch message.remedy {
        case .useSignIn:
            if let useSignIn { Button(tr("브라우저 로그인으로 다시 시도", "Retry With Browser Sign-In"), action: useSignIn) }
        case .chooseBrowser:
            if let signInPage {
                Button(tr("로그인 페이지 열기", "Open Sign-In Page")) { app.openInSelectedBrowser(signInPage) }
            }
        case .privacySettings:
            Button(tr("개인정보 보호 설정 열기", "Open Privacy Settings")) {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
            }
        case .installTools:
            Button(tr("도구 상태 보기", "Show Tools")) {
                app.settingsTab = .tools
                openSettings()
            }
        case nil:
            EmptyView()
        }
    }
}

struct SignInPicker: View {
    @Environment(AppModel.self) private var app

    private var sessions: [BrowserSession] {
        let found = app.signIns?.sessions ?? []
        return found.contains(app.session) ? found : [app.session] + found
    }

    var body: some View {
        Picker(tr("브라우저 로그인", "Browser sign-in"), selection: Binding(
            get: { app.session }, set: { value in app.update { $0.browserSession = value } }
        )) {
            ForEach(sessions) { Text(app.label($0)).tag($0) }
        }
        .task { await app.findSignIns() }
        .help(tr("이 브라우저의 로그인을 읽기만 하며 따로 저장하지 않습니다.",
                 "ClipBox only reads this browser's sign-in and never stores it."))
    }
}

struct FolderButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button {
            if let folder = Panels.chooseFolder(startingAt: app.outputDirectory) {
                app.update { $0.outputDirectoryPath = folder.path }
            }
        } label: {
            Label(app.outputDirectory.lastPathComponent, systemImage: "folder").lineLimit(1)
        }
        .help(tr("저장할 폴더: ", "Save to: ") + app.outputDirectory.path)
    }
}

/// Explanatory text below a group of settings.
struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The strip along the bottom of a screen: where files go, what is happening, and the main action.
struct ActionBar<Status: View, Actions: View>: View {
    @ViewBuilder let status: Status
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            FolderButton()
            status
            Spacer(minLength: 0)
            actions
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
