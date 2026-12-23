import ClipBoxCore
import Foundation

/// What went wrong in the user's words, and the one thing that would help.
struct UserMessage: Equatable {
    enum Remedy: Equatable {
        case useSignIn
        case chooseBrowser
        case privacySettings
        case installTools
    }

    let text: String
    var remedy: Remedy?
}

extension UserMessage {
    @MainActor
    init(_ error: Error, usedSignIn: Bool = true) {
        switch error {
        case let error as GalleryDlError: self.init(gallery: error)
        case let error as YtDlpError: self.init(ytDlp: error, usedSignIn: usedSignIn)
        case let error as DirectMediaDownloaderError: self.init(direct: error)
        case let error as ProcessRunnerError: self.init(process: error)
        case XWorkCoordinatorError.busy, is CollectionWorkCoordinatorError:
            self.init(text: tr("이 로그인으로 다른 작업이 진행 중입니다. 끝난 뒤 다시 시도해 주세요.",
                               "Another task is using this sign-in. Try again when it finishes."))
        case XWorkCoordinatorError.cooldown(let until, _):
            let time = until.formatted(date: .omitted, time: .shortened)
            self.init(text: tr("X가 요청을 제한해 \(time)까지 쉬고 있습니다. 받은 항목은 그대로 있습니다.",
                               "X limited requests, so ClipBox is pausing until \(time). Saved items are safe."))
        case is CollectionPreviewError:
            self.init(text: tr("확인한 지 오래되어 목록이 바뀌었을 수 있습니다. 다시 확인해 주세요.",
                               "This list may be out of date. Check again."))
        case CollectionRequestError.noMatchingMediaType:
            self.init(text: tr("이 모음에는 선택한 종류의 미디어가 없습니다.", "This collection has none of the selected media types."))
        case ArchiveStoreError.unsupportedSchema:
            self.init(text: tr("이 보관함은 다른 버전의 ClipBox에서 만들어 열 수 없습니다.",
                               "This library was made by a different version of ClipBox and can't be opened."))
        default:
            self.init(text: error.localizedDescription)
        }
    }

    @MainActor
    private init(gallery error: GalleryDlError) {
        switch error {
        case .unavailable:
            self.init(text: tr("X와 Instagram을 읽으려면 gallery-dl이 필요합니다.", "gallery-dl is needed for X and Instagram."),
                      remedy: .installTools)
        case .signInRequired(let site):
            self.init(text: tr("\(site) 로그인이 필요한 항목입니다.", "\(site) needs you to be signed in for this."), remedy: .useSignIn)
        case .authenticationRequired(let browser):
            self.init(text: tr("\(browser.displayName)의 선택한 프로필이 X에 로그인되어 있지 않습니다.",
                               "The selected \(browser.displayName) profile isn't signed in to X."), remedy: .chooseBrowser)
        case .sessionExpired:
            self.init(text: tr("X 로그인이 만료되었습니다. 브라우저에서 다시 로그인해 주세요.",
                               "Your X sign-in expired. Sign in again in your browser."), remedy: .chooseBrowser)
        case .securityChallenge:
            self.init(text: tr("X가 추가 확인을 요청했습니다. 브라우저에서 마친 뒤 30분쯤 후에 다시 시도해 주세요.",
                               "X asked for a security check. Finish it in your browser and try again in about 30 minutes."))
        case .rateLimited:
            self.init(text: tr("X가 요청을 잠시 제한했습니다. 받은 항목은 그대로 있으니 나중에 이어서 받아 주세요.",
                               "X is limiting requests for now. Saved items are safe; continue later."))
        case .accountMismatch:
            self.init(text: tr("브라우저에 로그인된 X 계정이 입력한 아이디와 다릅니다.",
                               "The X account signed in to your browser isn't the one you entered."), remedy: .chooseBrowser)
        case .accessDenied:
            self.init(text: tr("X가 접근을 거부했습니다. 비공개이거나 삭제된 게시물일 수 있습니다.",
                               "X denied access. The post may be private or removed."), remedy: .useSignIn)
        case .browserCookieAccessFailed(let browser, let reason):
            if reason == "permissionDenied" {
                self.init(text: tr("macOS가 \(browser.displayName) 로그인 정보 읽기를 막았습니다. 개인정보 보호 설정에서 ClipBox를 허용해 주세요.",
                                   "macOS blocked access to \(browser.displayName)'s sign-in. Allow ClipBox in Privacy settings."),
                          remedy: .privacySettings)
            } else {
                self.init(text: tr("\(browser.displayName)의 로그인 정보를 읽지 못했습니다. 다른 프로필을 골라 주세요.",
                                   "Couldn't read \(browser.displayName)'s sign-in. Choose another profile."), remedy: .chooseBrowser)
            }
        case .unsupportedSession:
            self.init(text: tr("설치된 gallery-dl에서는 이 로그인을 쓸 수 없습니다. Homebrew 버전의 gallery-dl을 설치하거나 다른 브라우저를 골라 주세요.",
                               "The installed gallery-dl can't use this sign-in. Install the Homebrew version or choose another browser."),
                      remedy: .chooseBrowser)
        case .missingAccountName:
            self.init(text: tr("좋아요를 읽으려면 X 아이디를 입력해 주세요.", "Enter your X handle to read Likes."))
        case .scanFailed, .malformedOutput:
            self.init(text: tr("사이트에서 항목을 읽지 못했습니다. 연결과 로그인을 확인하고 다시 시도해 주세요.",
                               "Couldn't read items from the site. Check your connection and sign-in, then try again."))
        }
    }

    @MainActor
    private init(ytDlp error: YtDlpError, usedSignIn: Bool) {
        switch error {
        case .unavailable:
            self.init(text: tr("동영상을 받으려면 yt-dlp가 필요합니다.", "yt-dlp is needed to download videos."), remedy: .installTools)
        case .mergerUnavailable:
            self.init(text: tr("영상과 소리를 합치려면 ffmpeg가 필요합니다.", "ffmpeg is needed to join video and audio."), remedy: .installTools)
        case .outputMissing:
            self.init(text: tr("받기는 끝났지만 완성된 파일이 없어 저장된 것으로 처리하지 않았습니다. 다시 시도해 주세요.",
                               "The finished file wasn't found, so it wasn't marked as saved. Try again."))
        case .inspectionFailed, .malformedMetadata, .downloadFailed:
            self.init(text: tr("동영상을 읽지 못했습니다. 비공개이거나 로그인이 필요하거나 지원하지 않는 주소일 수 있습니다.",
                               "Couldn't read the video. It may be private, need a sign-in or be unsupported."),
                      remedy: usedSignIn ? .chooseBrowser : .useSignIn)
        }
    }

    @MainActor
    private init(direct error: DirectMediaDownloaderError) {
        switch error {
        case .httpStatus(let status):
            self.init(text: tr("사이트가 파일을 주지 않았습니다 (HTTP \(status)).", "The site didn't provide the file (HTTP \(status))."))
        case .unavailable, .missingDirectURL, .downloadFailed:
            self.init(text: tr("파일을 받는 중 연결이 끊겼습니다. 다시 시도해 주세요.", "The connection failed while downloading. Try again."))
        }
    }

    @MainActor
    private init(process error: ProcessRunnerError) {
        switch error {
        case .timedOut:
            self.init(text: tr("응답이 너무 오래 걸려 멈췄습니다. 다시 시도해 주세요.", "This took too long and was stopped. Try again."))
        case .launchFailed:
            self.init(text: tr("필요한 도구를 실행하지 못했습니다.", "A required tool couldn't start."), remedy: .installTools)
        case .outputLimitExceeded:
            self.init(text: tr("목록이 너무 큽니다. 범위를 줄여 주세요.", "The list is too large. Choose a smaller range."))
        }
    }
}
