# Evidence-driven improvement

ClipBox runs normally without AI, background diagnostics, or extra site requests. The goal is to reduce repeated diagnosis and verification, not to diagnose every possible failure in advance.

## Local observation

The shared core observes the outermost link inspection/download, collection scan/sync (including paged X preview and retry), explicit X session check, and private adapter scan/sync/doctor. A dry-run is a scan; an expired/no-op preview, lock contention, cooldown and cancellation are not defect candidates. Partial sync catches contribute only attempted, failed work. Recovered transient errors and skipped archived items are not failures. Nested calls share a run, so an issue counts both failed occurrences and distinct affected operations without counting the same failure at both layers. Successful runs contribute aggregate duration; these totals are not normalized performance benchmarks.

The journal keys use finite public scope, stage, component, and typed failure categories. For thrown errors, the stage describes the observed outer operation unless a more precise partial-failure boundary is available. Errors with only generic extractor messages remain investigation candidates, not confirmed ClipBox defects. Authentication, dependency/configuration, permission, rate-limit and access problems are separated from candidates that warrant investigation. No recommendation authorizes another live request, a credential change, or a source edit.

The local journal is a bounded aggregate JSON file under the archive directory's `diagnostics/` subdirectory (also follows `CLIPBOX_DATA_DIR`). No titles, URLs, media IDs, cookies, browser profiles, private adapter names, error strings, subprocess output or personal paths are recorded. Private adapters share one category. No telemetry is uploaded. The journal is separate from portable archive backups. A cross-process file lock and atomic replacement protect concurrent GUI/CLI updates; failures to persist observations do not change actual operation outcomes.

The journal retains up to 128 issue categories and 256 KiB; entries and aggregate timing rows expire after 30 days without observations, on the next access. Counts are since first retained observation, not a rolling 30-day count. Reads may compact expired entries. There is no polling or background maintenance. An empty report means no retained observations, not proof that everything works. A corrupt or unsupported journal is not silently replaced; inspection reports an error. These intentionally coarse records cannot identify the specific media or prove which upstream version caused a problem. Inspect private/raw evidence only when a specific missing fact requires it and keep it outside the repository.

## Start or resume

1. Read AGENTS.md and STATE.md; compare only the needed current Git/working tree state using `git status -sb` and `git log -1 --oneline`. Do not repeat a successful build/test merely because a new chat began.
2. For an installed build containing this feature, run `clipbox issues --next --json`. To see the full bounded summary and operation counters, use `clipbox issues --json`; use `clipbox issues --id <id> --json` for an exact category. If using a checkout build, substitute the already-built binary. Do not build just to inspect a report when a compatible binary is available.
3. Start with the first failed boundary and typed component. Use existing tests, Git changes and the source entry points below. Only obtain external-tool versions or raw private evidence if needed; `clipbox status --json` can show dependencies without probing the media site.
4. Reproduce with a synthetic fixture where possible. Fix the shared invariant or contract; distinguish product defects, external changes, configuration, and unresolved causes. Verify only the affected behavior first.
5. Once reviewed with evidence, acknowledge the exact observed revision: `clipbox issues --acknowledge <id> --revision <uuid> --json`. This marks evidence reviewed, not a claim of repair. A fresh occurrence automatically reopens it. An outdated revision is rejected. A successful run alone never silently closes an issue.
6. Record the decision/validation in the relevant test, existing rule or meaningful commit. Keep STATE.md to live remaining work. Repeated exploration, fixture construction or deterministic judgments should be consolidated into existing tools/rules only when they reduce total cost.

## Focused verification

| Area | Start at | Existing test filter or command |
| --- | --- | --- |
| Journal, review, retention | `IssueJournal.swift` | `swift test --filter IssueJournalTests` |
| Links / yt-dlp | `ClipBoxService.swift`, `YtDlpClient.swift` | `swift test --filter 'testYtDlp|testSingleXPost'` |
| Collection scan, resume, retry | `CollectionSyncService.swift`, `GalleryDlClient.swift` | `swift test --filter 'testX|testInstagram|testYouTubeCollection|testRetryFailures|testRestartAfterCancellation|testCancelledFailureRetry'` |
| Browser/session | `BrowserSession.swift`, `GalleryDlClient.swift` | `swift test --filter BrowserSessionTests` |
| Private adapters | `PrivateAdapterManager.swift`, `PrivateAdapterSyncService.swift` | `swift test --filter testPrivateAdapter` |
| Archive / portability | `ArchiveStore.swift`, `BackupService.swift`, `HistoryExchangeService.swift` | `swift test --filter 'testArchive|testPortableBackup|testHistoryExchange'` |
| CLI | `ClipBoxCommand.swift` | `python3 tools/check-cli.py "$(swift build --show-bin-path)/clipbox"` after building |
| Installation | `tools/install-dev.sh`, `tools/uninstall-dev.sh` | `python3 tools/check-install.py "$(swift build --show-bin-path)"` after building both products |

Paths above refer to Sources/ClipBoxCore unless specified (CLI is Sources/ClipBoxCLI). Use focused tests while iterating; run the normal suite once for an integrated change. The CLI check uses a fake tool and temporary data/download directories. It tests CLI parsing, partial sync status, candidate aggregation, acknowledgment/reopening and diagnostic privacy without any browser login or network. The install check reuses built products and exercises install, two injected rename failures, update and removal in an isolated home. Before public release use the existing privacy audit and normal release workflow.

The journal does not observe shell installation/packaging, process crashes before the outer operation returns, arbitrary browser discovery, or every internal retry. Do not add extra instrumentation or automatic self-editing unless real repeated investigation demonstrates value. For installation errors begin with the existing script result and Git/test evidence. No automatic code modification, polling, AI scheduling, or raw log database is required.

For authentication friction, examine the optional `operations[].browserAuth` summary in `clipbox issues --json` (loader/Keychain call counts and time, not dialog counts). For the first paged X Preview, use `swift test --filter 'testFirstXPreview|testFailedNewPreview|testConsumedXPreview|BrowserAuthObservationTests'` and the optional upstream compatibility check `tools/check-gallery-auth.py` with the installed gallery-dl Python interpreter. Do not widen logs or persist cookies to investigate prompt counts.

For a first paged X Preview, multiple observed browser-cookie loads above the current two-load budget generate an advisory `redundantAuthentication` candidate, without counting a successful operation as failed. Do not apply that budget to multi-page syncs or media refreshes. The optional `securityCommands` and `securityCommandFailures` counters observe only the subprocess boundary; they do not observe individual macOS dialogs. The newest bridge sample and the newest failed bridge sample include only a finite phase, exception category, exit status and observation time. Keep machine control/telemetry lines out of error classification. See `tools/check-gallery-auth.py` for a real upstream extractor/pagination compatibility check with a synthetic API boundary and no real browser access.

A combined-process authentication optimization passed synthetic checks but regressed actual X preview. Keep the known-good independent identity/list process boundary until a replacement has evidence of equivalent behavior on real nonempty X previews. Do not automatically retry a failed combined scan using another authenticated request; recover the known-good path instead.
