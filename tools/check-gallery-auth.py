#!/usr/bin/env python3
"""Run with gallery-dl's Python interpreter. No actual browser, Keychain or network access."""
import io
import json
from pathlib import Path
import re
import subprocess
import sys
from http.cookiejar import Cookie

import gallery_dl
import requests
from gallery_dl import cookies
from gallery_dl.extractor import twitter


def forbidden(*args, **kwargs):
    raise AssertionError("Real network or subprocess forbidden")


requests.sessions.Session.request = forbidden
subprocess.Popen = forbidden
calls = []


def fake_key(*args, **kwargs):
    calls.append("keychain")
    return b"synthetic-only"


def fake_cookie(name, value):
    return Cookie(0, name, value, None, False, ".x.com", True, True,
                  "/", True, True, None, True, None, None, {})


def fake_load(spec):
    calls.append("load")
    cookies._get_mac_keyring_password("synthetic")
    return [fake_cookie("auth_token", "synthetic"), fake_cookie("twid", "u=424242")]


def fake_items(self):
    calls.append(self.subcategory)
    assert self.cookies.get("twid", domain=".x.com") == "u=424242"
    return iter(())


cookies._get_mac_keyring_password = fake_key
cookies.load_cookies = fake_load
twitter.TwitterAPI.user_by_rest_id = lambda self, uid: {
    "rest_id": uid, "core": {"screen_name": "ExampleUser"}}
twitter.TwitterLikesExtractor.items = fake_items
twitter.TwitterBookmarkExtractor.items = fake_items
source = (Path(__file__).resolve().parent.parent /
          "Sources/ClipBoxCore/GalleryBridge.swift").read_text()


def raw(name):
    return re.search(r"static let " + name + r' = #"""\n(.*?)\n"""#', source, re.S).group(1)


spec = ["chrome", None, None, None, ".x.com"]
sys.stdin = io.StringIO(json.dumps({
    "pageMode": True, "verifyOwner": True, "cookieSpec": spec}) + "\nproceed\n")
sys.argv = ["fixture", "", "--config-ignore", "--no-input", "--no-colors",
            "--no-postprocessors", "--dump-json", "-o",
            "extractor.twitter.cookies=" + json.dumps(spec),
            "-o", "extractor.cookies-update=false", "-o", "cache.file=null",
            "https://x.com/ExampleUser/likes", "https://x.com/i/bookmarks"]
try:
    exec(compile("\n".join(raw(n) for n in ("authPrelude", "identityFunction", "scriptBody")),
                 "<synthetic-bridge>", "exec"), {})
except SystemExit as exc:
    assert exc.code in (0, None), exc.code
assert calls.count("load") == calls.count("keychain") == 1, calls
assert "likes" in calls and "bookmark" in calls, calls
print("gallery-dl identity + two collections: one synthetic cookie load and one Keychain request.")
