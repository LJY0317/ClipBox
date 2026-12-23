# ClipBox

ClipBox is a native macOS app and command-line tool that saves videos and photos from links and from your own saved collections. It remembers what it has saved, so nothing downloads twice, even after you move the files to another drive or restore your history on another Mac.

## What it does

- **From a link.** Paste or drop a post or video address. A single item downloads right away. When an X or Instagram post holds several, you choose.
- **Saved items.** Check X Bookmarks and Likes, Instagram Saved videos, or YouTube Liked and Watch Later. You see the list first, then download what is new.
- **Library.** Every saved item is recorded by site and media ID, not by whether the file is still there.
- **Private sites.** Connect other sites with your own script, kept outside this repository.
- **Portable history.** Back up and restore, or export to Excel, CSV and JSONL.

ClipBox requests the best available quality and does not re-encode. It reads your browser's sign-in when needed and never stores passwords or cookies.

## Install

ClipBox needs macOS 27 or later and these tools:

```sh
brew install yt-dlp gallery-dl ffmpeg deno
```

There is no packaged release yet. Build and install from a checkout with Xcode 27:

```sh
tools/install-dev.sh
```

This puts the app in `~/Applications/ClipBox.app` and links the `clipbox` command into a folder on your `PATH`. `tools/uninstall-dev.sh` removes both and keeps your history, settings, backups and private adapters. If you used `CLIPBOX_APP_INSTALL_DIR` or `CLIPBOX_CLI_BIN_DIR` to install, pass the same values to uninstall.

Files are saved to `~/Downloads/ClipBox` unless you choose another folder.

## Command line

```sh
clipbox inspect "<url>"                       # what a link contains
clipbox download "<url>" --items 1,3          # all items, or the ones you pick
clipbox session list                          # browser profiles ClipBox can use
clipbox session check --browser chrome --profile "Profile 1"
clipbox scan x all --username ExampleUser --browser chrome --profile "Profile 1"
clipbox sync youtube watch-later --browser firefox --limit 200
clipbox sync x bookmarks --all                # the whole collection
clipbox backup create
clipbox history export history.xlsx
```

Run `clipbox --help` for every command, or `clipbox <command> --help` for one.

- `scan` only lists. `sync` downloads; add `--dry-run` to see what it would do.
- Collections read the newest 100 entries by default. Use `--limit` or `--all` to change that.
- Add `--json` for machine-readable output on standard output.
- Exit codes: 0 finished, 1 could not run, 2 ran but some items failed or remain. The result is still printed with code 2.

X Likes needs your handle. The handle only picks the timeline; the browser profile provides the sign-in. See [X browser sessions](docs/x-browser-sessions.md).

## Private sites

```sh
clipbox adapter init my-site
clipbox adapter doctor my-site
```

This creates a small script project under Application Support, with instructions an AI coding agent can follow. See the [adapter overview](docs/adapter-spec.md) and the [protocol](docs/private-adapter-protocol.md).

## Diagnostics

ClipBox counts failures locally, by category only: no addresses, accounts or error text, and nothing is uploaded. `clipbox issues --next --json` returns the next one worth looking at. See [evidence-driven improvement](docs/improvement-workflow.md).

## Development

```sh
swift build
swift test --parallel                         # needs Xcode
python3 tools/check-cli.py "$(swift build --show-bin-path)/clipbox"
swift run ClipBoxApp
```

[Architecture](docs/architecture.md) explains how the code is organized, and the [roadmap](ROADMAP.md) lists what is planned.

`CLIPBOX_DATA_DIR` and `CLIPBOX_DOWNLOAD_DIR` keep a development run away from your real history and files. `CLIPBOX_YTDLP_PATH`, `CLIPBOX_GALLERYDL_PATH`, `CLIPBOX_FFMPEG_PATH`, `CLIPBOX_DENO_PATH` and `CLIPBOX_CURL_PATH` select specific tools.

macOS ties privacy permissions to an app's signature. `tools/setup-local-signing.sh` creates a local signing identity so that permissions survive rebuilds. It is for your own Mac only, not for distribution. If you set `CLIPBOX_CODESIGN_IDENTITY`, packaging fails rather than falling back to another identity.

## License

MIT. See [LICENSE](LICENSE).
