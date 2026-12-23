import AppKit
import SwiftUI

@main
struct ClipBoxApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("ClipBox", id: "main") {
            Group {
                switch delegate.model {
                case .success(let model): RootView().environment(model)
                case .failure(let error): LaunchFailureView(message: UserMessage(error))
                }
            }
            .environment(\.locale, LanguageSettings.shared.current.locale)
            .frame(minWidth: 760, minHeight: 500)
        }
        .defaultSize(width: 980, height: 680)

        Settings {
            if case .success(let model) = delegate.model {
                SettingsView().environment(model)
                    .environment(\.locale, LanguageSettings.shared.current.locale)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Result { try AppModel() }

    /// Thumbnails show what the user saved, so they are fetched without cookies and never reach the disk.
    func applicationWillFinishLaunching(_ notification: Notification) {
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 0)
        HTTPCookieStorage.shared.cookieAcceptPolicy = .never
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard case .success(let model) = model, model.isBusy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = tr("작업이 진행 중입니다. 종료할까요?", "ClipBox is still working. Quit anyway?")
        alert.informativeText = tr("이미 받은 항목은 그대로 있고, 나머지는 다음에 이어서 받을 수 있습니다.",
                                   "Saved items stay saved. You can download the rest later.")
        alert.addButton(withTitle: tr("중지하고 종료", "Stop and Quit"))
        alert.addButton(withTitle: tr("계속 진행", "Keep Working"))
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        Task {
            await model.stopEverything()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
