# Architecture

One Swift core, two front ends. The app and the CLI call the same services and contain no download logic of their own.

```text
ClipBoxApp (SwiftUI)      ClipBoxCLI
          \                 /
           ClipBoxService          links and history
           CollectionService       scan, preview, sync, retry
                   |
              MediaFetcher         the only path from "item" to "recorded file"
             /     |      \
     YtDlpClient  GalleryDlClient  DirectMediaDownloader (curl)
             \     |      /
             ProcessRunner         every child process
                   |
              ArchiveStore         SQLite history
```

| Folder in `Sources/ClipBoxCore` | Owns |
| --- | --- |
| `Runtime` | Finding tools, running processes, paths, preferences |
| `Engines` | yt-dlp, gallery-dl, curl and browser sign-ins |
| `Links` | What a link contains, and downloading one item |
| `Collections` | Built-in and private collections, work leases, X cooldowns |
| `Adapters` | The private adapter protocol |
| `Archive` | History, backup, import and export |
| `Diagnostics` | Local failure counts |

In `Sources/ClipBoxApp`, `Models` hold state and call the core, `Views` draw it, and `Support` has text, error messages and file panels. Errors are typed in the core and worded for people only in `UserMessage.swift`.

## Rules worth knowing

- **Identity.** An item is `site + canonical media ID`. A link and a collection that lead to the same media give the same ID, so it is saved once. Files can move freely.
- **A download is recorded only when the finished file exists.** yt-dlp exits successfully even when it could not join video and audio, so its exit code is not enough. Stopping leaves an item unfinished, not failed.
- **Tools run with ClipBox's own environment plus the usual Homebrew folders on `PATH`.** An app opened from Finder does not get the shell's `PATH`, and yt-dlp must find ffmpeg and deno. The user's own yt-dlp and gallery-dl configuration is ignored.
- **A preview is a promise.** `syncPreview` downloads exactly the reviewed items, once, and refuses after ten minutes. `sync` always lists again.
- **Built-in sites and private adapters differ only in how items are listed.** Everything after that is shared.
- **Collection membership is separate from downloads.** It is stored per site, account, collection and item. For X the account is the one X itself confirmed, and a sync refuses to write without that.
- **Media addresses expire.** When one is refused, ClipBox reads that single post again, once.
- **The archive refuses a database from a newer version** instead of changing it.

A post with several videos has one post ID and several media IDs, so each video is its own item and the post ID is kept as the source ID.
