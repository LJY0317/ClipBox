# Agent instructions

These rules apply to AI coding agents working on the public ClipBox repository.

## Privacy boundary

- Never add a user's private/custom site hostname, URL, selector, endpoint, account identifier, cookie, token, session value, download history, or personal storage path to this repository.
- Private/custom adapters and profiles belong in ClipBox's OS user-data directory, outside the Git checkout.
- Use reserved example domains such as `example.invalid` in docs, tests, examples, and fixtures.
- Do not copy private runtime logs or diagnostic output into issues, tests, docs, or commits without redaction.
- Run `tools/privacy_check.py --staged` before committing and `tools/prepublish_audit.sh` before publishing.

## Architecture

- Keep download, archive, format-selection, and adapter logic in the shared core.
- CLI and GUI are first-class frontends; neither should duplicate download logic.
- The product is currently macOS-only. Use Swift for the core and CLI, SwiftUI for the GUI, and AppKit selectively for macOS integrations that SwiftUI does not cover cleanly.
- Treat `site + canonical media ID` as archive identity when a platform exposes a stable ID.
- Do not use a local file's current presence as the sole indication that media was already downloaded.
- Preserve import/export portability. Do not keep code for old formats: when the archive or settings format changes, convert existing data once and refuse any other format without changing it.

## Development

- Prefer small, testable changes.
- Keep the project buildable with Swift Package Manager unless an Xcode project is explicitly added for application signing, packaging, and release distribution.
- Preserve existing user changes and avoid unrelated rewrites.
- Write commit messages for meaningful changes at reviewable, PR-like quality: use a concise imperative subject and a descriptive body that records motivation, major implementation choices, validation performed, and noteworthy follow-up or limitations when relevant. Optimize Git history for later retrospection rather than terse one-line summaries.
- Add tests for filename normalization, archive identity, import/export, and adapter behavior as those modules are implemented.
- Public adapter examples must not require personal credentials.
- Do not add generated downloads, history exports, databases, cookies, logs, or local configuration to Git.


## Evidence-driven improvement

- For issue-driven work, start with STATE.md, the relevant current Git changes, and `clipbox issues --next --json` (or the compatible checkout binary). Read the full summary or an exact issue only as needed; no repeated full logs, scans, or live-site requests.
- Use [docs/improvement-workflow.md](docs/improvement-workflow.md) for the component/test entry points, failure classification, evidence bounds and focused verification. Acknowledge only the reviewed revision with evidence; recurrence reopens it. Do not infer repair from an unrelated successful run.
- Use existing synthetic fixtures and `tools/check-cli.py` before requesting live authenticated operations. Promote repeated diagnoses into shared typed rules, focused tests, or existing tools only when their demonstrated savings justify the cost. Keep normal runs AI-free and event-driven; do not add raw/private diagnostics or background probes by default.
- Keep STATE.md limited to current goals, decisions, unfinished work and exact resume points. Actual Git state and test results are authoritative, not old copied summaries.
