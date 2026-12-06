#!/usr/bin/env python3
"""Check installation and rollback using already-built products, an isolated home,
and a one-shot rename failure. Does not change the real installed app or CLI.
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 tools/check-install.py <built-products-directory>")
    products = Path(sys.argv[1]).resolve(strict=True)
    for name in ("ClipBoxApp", "clipbox"):
        if not (products / name).is_file():
            raise SystemExit(f"Missing built product: {name}")
    repo = Path(__file__).resolve().parent.parent
    with tempfile.TemporaryDirectory(prefix="clipbox-install-check-") as tmp:
        root = Path(tmp).resolve()
        home, shims, links = (root / name for name in ("home", "shims", "links"))
        for directory in (home, shims, links):
            directory.mkdir()
        runtime = home / "Library/Application Support/ClipBox/bin/clipbox"
        app = home / "Applications/ClipBox.app"
        link = links / "clipbox"
        (shims / "swift").write_text(
            '#!/bin/sh\ncase " $* " in *" --show-bin-path "*) printf "%s\\n" "$TEST_PRODUCTS";;'
            ' *" --product "*) :;; *) exit 99;; esac\n', encoding="utf-8")
        (shims / "mv").write_text(
            '#!/bin/sh\nif [ "$TEST_FAIL" = backup ] && [ "$1" = "$TEST_RUNTIME" ]; then exit 42; fi\n'
            'if [ "$TEST_FAIL" = replace ] && [ "$2" = "$TEST_RUNTIME" ]; then\n'
            '  case "$1" in */clipbox) exit 42;; esac\nfi\nexec /bin/mv "$@"\n', encoding="utf-8")
        for shim in shims.iterdir():
            shim.chmod(0o700)
        env = dict(os.environ, HOME=str(home), CLIPBOX_APP_INSTALL_DIR=str(app.parent),
                   CLIPBOX_CLI_BIN_DIR=str(links), CLIPBOX_CODESIGN_IDENTITY="-",
                   TEST_PRODUCTS=str(products), TEST_RUNTIME=str(runtime),
                   PATH=str(shims) + ":" + str(links) + ":/usr/bin:/bin:/usr/sbin:/sbin")

        def run(script, failure=""):
            return subprocess.run(["/bin/sh", str(repo / "tools" / script)], cwd=repo,
                                  env=dict(env, TEST_FAIL=failure), text=True, capture_output=True,
                                  timeout=60)

        def clean_staging():
            assert not list(app.parent.glob(".clipbox-*"))
            assert not list(runtime.parent.glob(".clipbox-*"))

        result = run("install-dev.sh")
        assert result.returncode == 0, result.stderr + result.stdout
        assert app.is_dir() and link.resolve() == runtime
        assert runtime.read_bytes() == (products / "clipbox").read_bytes()
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(app)], check=True)
        clean_staging()

        # Distinguish the previous installation from the replacement.
        old_app = app / "rollback-test-marker"
        old_app.write_text("previous app", encoding="utf-8")
        runtime.write_bytes(b"previous cli")
        for failure in ("backup", "replace"):
            result = run("install-dev.sh", failure)
            assert result.returncode != 0, result.stdout
            assert old_app.read_text(encoding="utf-8") == "previous app"
            assert runtime.read_bytes() == b"previous cli"
            assert link.resolve() == runtime
            clean_staging()
        result = run("install-dev.sh")
        assert result.returncode == 0, result.stderr + result.stdout
        assert not old_app.exists()
        assert runtime.read_bytes() == (products / "clipbox").read_bytes()
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(app)], check=True)
        data = runtime.parent.parent / "preserve-test-data"
        data.write_text("preserve", encoding="utf-8")
        result = run("uninstall-dev.sh")
        assert result.returncode == 0, result.stderr + result.stdout
        assert not app.exists() and not link.is_symlink() and not runtime.exists()
        assert data.read_text(encoding="utf-8") == "preserve"
    print("Isolated install, rollback (backup/replace failure), update and uninstall passed.")


if __name__ == "__main__":
    main()
