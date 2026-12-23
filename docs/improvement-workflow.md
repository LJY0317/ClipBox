# Evidence-driven improvement

ClipBox runs normally without AI, background diagnostics, or extra site requests. The goal is to reduce repeated diagnosis and verification, not to diagnose every possible failure in advance.

## Local observation

The shared core records the outcome of link inspection and download, collection scan and sync, X session checks and private adapter runs. Expired previews, lock contention, cooldowns and cancellations are not failures, and recovered errors and skipped items are not counted. Nested calls share one run, so a failure is counted once.

- The journal is `diagnostics/` under the archive directory (also with `CLIPBOX_DATA_DIR`). It is not part of archive backups and nothing is uploaded.
- It stores counts, durations and fixed categories only. It never stores titles, URLs, media IDs, cookies, profiles, adapter names, error text or paths.
- It keeps up to 128 categories and 256 KiB. Entries expire 30 days after their last observation.
- A generic extractor error is an investigation candidate, not a confirmed defect. An empty report means nothing was recorded, not that everything works. A corrupt journal is reported, not replaced.
- A recommendation never authorizes a live request, a credential change or a code edit.

## Start or resume

1. Read AGENTS.md and STATE.md; compare only the needed current Git/working tree state using `git status -sb` and `git log -1 --oneline`. Do not repeat a successful build/test merely because a new chat began.
2. For an installed build containing this feature, run `clipbox issues --next --json`. To see the full bounded summary and operation counters, use `clipbox issues --json`; use `clipbox issues --id <id> --json` for an exact category. If using a checkout build, substitute the already-built binary. Do not build just to inspect a report when a compatible binary is available.
3. Start with the first failed boundary and typed component. Use existing tests, Git changes and the source entry points below. Only obtain external-tool versions or raw private evidence if needed; `clipbox status --json` can show dependencies without probing the media site.
4. Reproduce with a synthetic fixture where possible. Fix the shared invariant or contract; distinguish product defects, external changes, configuration, and unresolved causes. Verify only the affected behavior first.
5. Once reviewed with evidence, acknowledge the exact observed revision: `clipbox issues --acknowledge <id> --revision <uuid> --json`. This marks evidence reviewed, not a claim of repair. A fresh occurrence automatically reopens it. An outdated revision is rejected. A successful run alone never silently closes an issue.
6. Record the decision/validation in the relevant test, existing rule or meaningful commit. Keep STATE.md to live remaining work. Repeated exploration, fixture construction or deterministic judgments should be consolidated into existing tools/rules only when they reduce total cost.

## Focused verification

| Area | Start at | Test filter or command |
| --- | --- | --- |
| Journal, review, retention | `Diagnostics/IssueJournal.swift` | `swift test --filter IssueJournalTests` |
| Links, yt-dlp, downloading | `Links/`, `Engines/YtDlpClient.swift` | `swift test --filter LinkTests` |
| Collections, resume, retry | `Collections/CollectionService.swift`, `Engines/GalleryDlClient.swift` | `swift test --filter CollectionTests` |
| Browser sign-ins | `Engines/BrowserSession.swift` | `swift test --filter BrowserSessionTests` |
| Processes, tools, preferences | `Runtime/` | `swift test --filter RuntimeTests` |
| Private adapters | `Adapters/` | `swift test --filter PrivateAdapterTests` |
| Archive and portability | `Archive/` | `swift test --filter ArchiveTests` |
| gallery-dl compatibility | `Engines/GalleryBridge.swift` | `tools/check-gallery-auth.py`, run with gallery-dl's own Python |
| CLI | `ClipBoxCommand.swift` | `python3 tools/check-cli.py "$(swift build --show-bin-path)/clipbox"` after building |
| Installation | `tools/install-dev.sh`, `tools/uninstall-dev.sh` | `python3 tools/check-install.py "$(swift build --show-bin-path)"` after building |

`Tests/ClipBoxCoreTests/Fixtures.swift` holds one set of stand-ins for yt-dlp, gallery-dl and curl. Steer them with small files instead of writing a new fake for each test.

Paths above refer to Sources/ClipBoxCore unless specified (CLI is Sources/ClipBoxCLI). Use focused tests while iterating; run the normal suite once for an integrated change. The CLI check uses a fake tool and temporary data/download directories. It tests CLI parsing, partial sync status, candidate aggregation, acknowledgment/reopening and diagnostic privacy without any browser login or network. The install check reuses built products and exercises install, two injected rename failures, update and removal in an isolated home. Before public release use the existing privacy audit and normal release workflow.

The journal does not observe shell installation/packaging, process crashes before the outer operation returns, arbitrary browser discovery, or every internal retry. Do not add extra instrumentation or automatic self-editing unless real repeated investigation demonstrates value. For installation errors begin with the existing script result and Git/test evidence. No automatic code modification, polling, AI scheduling, or raw log database is required.

For password prompts and first-preview authentication, see [X browser sessions](x-browser-sessions.md#password-prompts). Focused check: `swift test --filter 'CollectionTests|BrowserAuthObservationTests'`. More than two cookie loads in a first paged preview creates an advisory `redundantAuthentication` candidate. Do not apply that budget to multi-page syncs or media refreshes.
