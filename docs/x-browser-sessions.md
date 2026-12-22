# X browser sessions

How ClipBox uses an existing X login, why it works this way, and what to check when it fails. X's web interfaces are undocumented and can change. Tool behavior was checked against gallery-dl 1.32.11 to 1.32.20 and yt-dlp 2026.08.19.

## Choosing a connection

| Method | Behavior | ClipBox |
| --- | --- | --- |
| Chrome, Brave or Firefox profile | Normal browser login, read again when a job starts | Recommended. Select the exact profile |
| Browser without a profile | The tool may pick the most recently used database, which can belong to another account | Avoid |
| Firefox container | Select the container and the profile | Advanced |
| Safari store | Works when the selected store holds the login and gallery-dl can read its format | Best effort |
| `cookies.txt` or pasted cookies | Plaintext secrets that leak or go stale | Not supported |

"Test connection" makes a small authenticated Bookmarks request, and a Likes request when a handle is entered. "Find X sessions" checks discovered profiles one at a time after a click. ClipBox does not probe accounts at launch or switch accounts after a failure. A handle identifies the Likes timeline; it does not authenticate. An empty successful response does not prove the handle belongs to the signed-in account.

Chrome may ask for **Chrome Safe Storage** through macOS. This is the browser's encryption key, not the X password. Let the user decide; never tell them to grant permanent access. Firefox avoids this prompt.

## Safari

- Safari 17 and later keep a separate cookie store for each profile. gallery-dl opens the first default file it finds and ignores the profile argument, so an old readable file can hide the real one. A cookie count does not prove a login.
- ClipBox lists the legacy default files and Safari's own `WebKit/WebsiteDataStore/*/Cookies/Cookies.binarycookies`. It names a store only when SafariTabs has a real profile record for the same UUID. It does not scan other apps' containers or copy cookie files.
- Selecting a store needs a Python-based gallery-dl (absolute Python shebang, such as the Homebrew package).
- Permission denied and "readable but not signed in" are reported separately. On the development Mac, access was denied while the app was ad-hoc signed and changed on every build. A stable local signing identity fixed that. `tools/setup-local-signing.sh` creates it for local installs only.
- Terminal having access does not prove the app has it. A sandboxed distribution would need another access route.

## Boundaries

- gallery-dl owns X endpoints, query IDs, headers and CSRF handling. `auth_token` is the login cookie. A missing `ct0` alone is not a failure, because the extractor can create it.
- ClipBox owns normalization, deduplication, download state, retries and the interface.
- Never put cookies in arguments, environment variables, logs, SQLite, preferences or exported files. ClipBox creates no cookie file, but a browser or tool may use its own temporary copy.
- Preferences keep only the verified profile and the optional handle. "Forget" removes them.
- A Keychain copy of the session, a browser extension and an app-owned login were considered and not adopted. Each adds a second session or more permissions without a clear benefit.

## Preview and sync

- Preview loads one timeline page at a time. The cursor stays in memory. The first preview verifies the identity in one process, takes the owner lease, then lists the collections in a second process that checks the owner again. Sync may reuse loaded pages, and checks the account before writing.
- Likes and Bookmarks share one download per media ID. Membership is stored by server-verified X user ID and means "seen in this collection", not "still there". A sync refuses to write when the identity cannot be verified. Older rows stay in an `unknown` namespace.
- Do not use the post date as a checkpoint: an old post can be newly liked. Run a full scan first and repeat it from time to time.
- Requests run in sequence with 1–2 second delays and bounded retries. Limited scans stop at a rate limit. Full scans wait for the reset, up to six hours, and can be stopped.
- A full sync records post metadata before downloading, so an interrupted run finishes those posts first. It never stores cursors, direct media URLs or session tokens.
- `scans/` keeps the latest and previous snapshot for each route, handle and scope (mode 0600). A missing item is never treated as deleted.
- `date_bookmarked` comes from gallery-dl. No exact like time exists.
- Thumbnails use URLs already in the timeline response. They load only for visible rows, without cookies, into memory.

## Password prompts

The first paged preview reads browser cookies twice, once in each process. In a verified Chrome run this produced two `security` commands and four macOS dialogs. That is the expected cost. macOS can show two dialogs for one command; the reason is not known.

An earlier version merged the two processes to reduce prompts. It passed synthetic tests and broke real previews. Do not bring it back without equal results on a real, nonempty preview with account isolation intact. To reduce prompts, try a signed-in Firefox profile first.

`clipbox issues --json` shows `operations[].browserAuth` (cookie loads, Keychain requests, `securityCommands`, `securityCommandFailures`) and `lastFailedBridge` (phase, exception category, exit code, time). It cannot count dialogs, and a missing counter does not prove zero requests. `lastFailedBridge` is the last failure, not necessarily the latest run. Do not change Keychain permissions or store credentials to remove prompts.

`tools/check-gallery-auth.py`, run with gallery-dl's own Python, checks both processes with synthetic cookies and no network.

## Sources

- [gallery-dl cookies](https://github.com/mikf/gallery-dl/blob/v1.32.11/gallery_dl/cookies.py), [X extractor](https://github.com/mikf/gallery-dl/blob/v1.32.11/gallery_dl/extractor/twitter.py), [authentication](https://github.com/mikf/gallery-dl#authentication), [configuration](https://github.com/mikf/gallery-dl/blob/v1.32.11/docs/configuration.rst)
- [yt-dlp cookies](https://github.com/yt-dlp/yt-dlp/wiki/FAQ#how-do-i-pass-cookies-to-yt-dlp), [Safari permission issue](https://github.com/yt-dlp/yt-dlp/issues/7392)
- [Safari profiles](https://support.apple.com/en-us/105100), [Keychain Services](https://developer.apple.com/documentation/security/keychain-services), [App Sandbox](https://developer.apple.com/documentation/security/app-sandbox), [Firefox report of double Keychain dialogs](https://bugzilla.mozilla.org/show_bug.cgi?id=1582486)
