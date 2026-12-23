import Foundation

public enum GalleryDlError: Error, LocalizedError, Sendable {
    case unavailable
    case unsupportedSession(String)
    case rateLimited(TimeInterval?)
    case sessionExpired
    case securityChallenge
    case accessDenied
    case accountMismatch
    case missingAccountName
    case authenticationRequired(BrowserCookieSource)
    /// The named site needs a signed-in browser and none (or an unusable one) was supplied.
    case signInRequired(String)
    case browserCookieAccessFailed(BrowserCookieSource, String)
    case scanFailed(String)
    case malformedOutput(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            "gallery-dl is not installed or could not be found. Install gallery-dl, then try again."
        case .missingAccountName:
            "X Likes requires an X account name so ClipBox can open that account's Likes URL."
        case .unsupportedSession(let message):
            message
        case .rateLimited(let retryAfter):
            retryAfter.map { "X rate limit reached. Retry after about \(Int($0.rounded(.up))) seconds. Successful downloads remain archived." }
                ?? "X rate limit reached. ClipBox will pause before another X request. Successful downloads remain archived."
        case .sessionExpired:
            "X rejected this session. Sign in again in the selected browser profile, then test the connection."
        case .securityChallenge:
            "X requested an additional security check. ClipBox stopped instead of retrying automatically. Complete the check in the selected browser, then test the connection once."
        case .accountMismatch:
            "The selected browser is signed in to a different X account. Start a new Preview after choosing the correct account."
        case .accessDenied:
            "X denied this request. This does not by itself mean the account is suspended; the content may be unavailable, restricted, or the extractor may need an update."
        case .authenticationRequired(let browser):
            browser == .safari
                ? "The selected Safari profile/store is readable, but it does not contain a usable X login. Choose the Safari profile where you are signed in to X, then use Test connection. Refresh local sessions only refreshes local stores and does not sign you in."
                : "No usable X login session was received from \(browser.displayName). Sign in to X in the selected profile, then retry. Changing the account handle does not sign you in."
        case .signInRequired(let site):
            "\(site) needs a signed-in browser. Choose the browser profile where you are signed in to \(site) and try again."
        case .browserCookieAccessFailed(let browser, let reason):
            switch reason {
            case "permissionDenied":
                "macOS denied this process access to \(browser.displayName)'s cookie store. If Terminal can read it but the installed ClipBox app cannot, review the installed app's privacy grant and code-signing identity, then reopen ClipBox."
            case "storeMissing":
                "The selected \(browser.displayName) cookie store was not found. Refresh the store list and choose an existing profile."
            case "unsupportedFormat":
                "The selected Safari store could not be parsed. Try another store or use Chrome / Firefox."
            default:
                "Could not decrypt \(browser.displayName)'s cookies. Check the selected profile and the macOS Keychain prompt."
            }
        case .scanFailed(let message):
            "Could not read the collection: \(message)"
        case .malformedOutput(let message):
            "gallery-dl returned data ClipBox could not understand: \(message)"
        }
    }
}

extension GalleryDlError {
    static func classifyError(_ text: String, browser: BrowserCookieSource?) -> GalleryDlError? {
        let message = GalleryBridge.stderrWithoutPrivatePageState(text).lowercased()
        // Status codes require HTTP/error context, not a digit substring in a
        // URL, traceback line number, media ID or telemetry duration.
        func hasStatus(_ code: Int) -> Bool {
            let pattern = #"(?m)(?:^\s*|\bhttp(?:/[0-9.]+)?(?:\s+(?:error|status))?\s*[:=]?\s+|\b(?:status(?:_code| code)?|http error)\s*[:=]\s*|\]\s*(?:error|warning):\s*|\b(?:abortextraction|httperror|authorizationerror)\s*[: ]\s*)(\#(code))(?:\b)(?![.\d])"#
            return message.range(of: pattern, options: .regularExpression) != nil
        }
        if let browser {
            if message.contains("permission denied") || message.contains("operation not permitted") {
                return .browserCookieAccessFailed(browser, "permissionDenied")
            }
            if message.contains("filenotfounderror") || message.contains("no such file or directory") || message.contains("unable to find") && message.contains("cookies") {
                return .browserCookieAccessFailed(browser, "storeMissing")
            }
            if browser == .safari, message.contains("cookies:") && (message.contains("struct.error") || message.contains("invalid")) {
                return .browserCookieAccessFailed(browser, "unsupportedFormat")
            }
            if message.contains("could not be decrypted") || message.contains("unable to find") && message.contains("cookies") ||
                message.contains("failed to decrypt") || message.contains("keychain") && message.contains("failed") {
                return .browserCookieAccessFailed(browser, "Cookie access failed")
            }
        }
        if message.contains("captcha") || message.contains("security challenge") || message.contains("additional verification") ||
            message.contains("challenge_required") || message.contains("temporarily locked") {
            return .securityChallenge
        }
        if message.contains("ratelimit") || message.contains("rate limit") || hasStatus(429) || message.contains("too many requests") {
            return .rateLimited(retryAfter(from: message))
        }
        if message.contains("could not authenticate") || message.contains("authorizationerror") || hasStatus(401) || message.contains("401 unauthorized") {
            return .sessionExpired
        }
        if message.contains("authrequired") || message.contains("authenticated cookies needed") {
            return browser.map { .authenticationRequired($0) } ?? .signInRequired("X")
        }
        if hasStatus(403) || message.contains("403 forbidden") || message.contains("forbidden") { return .accessDenied }
        return nil
    }

    private static func retryAfter(from text: String) -> TimeInterval? {
        for pattern in ["retry-after[:= ]+(\\d+)", "retry after[:= ]+(\\d+)"] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text),
                  let seconds = TimeInterval(text[range]), seconds > 0 else { continue }
            return min(seconds, 6 * 60 * 60)
        }
        return nil
    }
}
