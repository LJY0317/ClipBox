#!/usr/bin/env python3
"""Exercise CLI contracts with isolated, synthetic inputs and no network."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 tools/check-cli.py /path/to/built/clipbox")
    binary = Path(sys.argv[1]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="clipbox-cli-check-") as root:
        root = Path(root)
        engine = root / "yt-dlp"
        calls = root / "calls"
        engine.write_text(
            """#!/bin/sh
echo call >> "$CLIPBOX_FIXTURE_CALLS"
case " $* " in
  *" --flat-playlist "*) echo '{"entries":[{"id":"fixture-bad","title":"Synthetic item","url":"https://example.invalid/fixture-bad"}]}' ;;
  *" --dump-single-json "*) echo '{"id":"fixture-bad","extractor_key":"Youtube","title":"Synthetic item","formats":[]}' ;;
  *" --output "*) echo 'synthetic failure: https://example.invalid/fixture?private=do-not-retain' >&2; exit 2 ;;
  *) exit 99 ;;
esac
""", encoding="utf-8")
        engine.chmod(0o700)
        env = dict(os.environ, CLIPBOX_DATA_DIR=str(root / "data"),
                   CLIPBOX_DOWNLOAD_DIR=str(root / "downloads"),
                   CLIPBOX_YTDLP_PATH=str(engine), CLIPBOX_FFMPEG_PATH="/usr/bin/true", CLIPBOX_FIXTURE_CALLS=str(calls))

        def run(*args, code=0):
            p = subprocess.run([str(binary), *args], env=env, text=True,
                               capture_output=True, timeout=20)
            assert p.returncode == code, (args, p.returncode, p.stdout, p.stderr)
            return p.stdout

        def read(*args, code=0):
            return json.loads(run(*args, "--json", code=code))

        assert "Usage:" in run("download", "--help")
        run("download", "--unknown", "https://example.invalid/test", code=1)
        assert not calls.exists(), "Argument/help validation ran the downloader"
        assert read("issues") == {"issues": [], "operations": []}
        assert read("issues", "--next") is None
        run("issues", "--next", "--id", "invalid", code=1)

        # An item number that the link does not have is refused before anything downloads.
        inspected = read("inspect", "https://example.invalid/fixture-bad")
        assert [asset["media"]["mediaID"] for asset in inspected["assets"]] == ["fixture-bad"]
        run("download", "https://example.invalid/fixture-bad", "--items", "2", code=1)
        assert read("history") == []

        preview = read("sync", "youtube", "liked", "--dry-run", "--limit", "1")
        assert preview["dryRun"] and preview["failed"] == 0
        assert read("issues")["issues"] == []
        for _ in range(2):
            outcome = read("sync", "youtube", "liked", "--limit", "1", code=2)
            assert outcome["failed"] == 1
        issue = read("issues", "--next")
        assert issue["id"] == "youtube.download.ytDlp.runtimeFailure", issue
        assert issue["occurrences"] == 2 and issue["affectedRuns"] == 2
        assert not issue["reviewed"]
        assert read("issues", "--id", issue["id"]) == issue
        report = run("issues", "--json")
        assert all(value not in report for value in ("fixture-bad", "example.invalid", "do-not-retain"))
        assert read("issues", "--acknowledge", issue["id"], "--revision", issue["revision"])["reviewed"]
        assert read("issues", "--next") is None
        read("sync", "youtube", "liked", "--limit", "1", code=2)
        recurrent = read("issues", "--next")
        assert recurrent["occurrences"] == 3 and not recurrent["reviewed"]
        assert recurrent["revision"] != issue["revision"]
        run("issues", "--acknowledge", issue["id"], "--revision", issue["revision"], code=1)
        assert read("issues", "--next") == recurrent
    print("CLI contracts passed (isolated synthetic inputs).")


if __name__ == "__main__":
    main()
