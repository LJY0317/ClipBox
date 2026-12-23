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
import os
from gallery_dl import cookies
from gallery_dl.extractor import twitter


def forbidden(*args, **kwargs):
    raise AssertionError("Real network or subprocess forbidden")


if len(sys.argv) == 1:
    for mode in ("identity", "list"):
        subprocess.run([sys.executable, "-I", __file__, mode], check=True,
                       env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"))
    print("Independent X identity and list processes passed.")
    raise SystemExit(0)

mode = sys.argv[1]
assert mode in ("identity", "list")
requests.sessions.Session.request = forbidden
subprocess.Popen = forbidden
calls = []


def fake_security(*args):
    assert args[:2] == ("security", "find-generic-password")
    calls.append("security")
    return type("SyntheticProcess", (), {"returncode": 0})(), b"synthetic-only"

def fake_key(*args, **kwargs):
    calls.append("keychain")
    return cookies.Popen_communicate("security", "find-generic-password")[1]


def fake_cookie(name, value):
    return Cookie(0, name, value, None, False, ".x.com", True, True,
                  "/", True, True, None, True, None, None, {})


def fake_load(spec):
    calls.append("load")
    cookies._get_mac_keyring_password("synthetic")
    return [fake_cookie("auth_token", "synthetic"), fake_cookie("twid", "u=424242")]


# Exercise gallery-dl's actual extractor, pagination and response handling,
# replacing only the API boundary. Do not replace the extractor items method.
def fake_api_call(self, endpoint, params, *args, **kwargs):
    kind = endpoint.rsplit("/", 1)[-1]
    calls.append(kind)
    assert self.extractor.cookies.get("twid", domain=".x.com") == "u=424242"
    if kind in ("UserByRestId", "UserByScreenName"):
        user = {
            "rest_id": "424242",
            "core": {"screen_name": "ExampleUser", "name": "Synthetic",
                     "created_at": "Mon Jan 01 00:00:00 +0000 2024"},
            "relationship_counts": {}, "tweet_counts": {}, "location": {},
            "verification": {}, "privacy": {}, "profile_bio": {},
        }
        return {"data": {"user": {"result": user}}}
    if kind == "Likes":
        return {"data": {"user": {"result": {"timeline": {
            "timeline": {"instructions": []}}}}}}
    if kind == "Bookmarks":
        return {"data": {"bookmark_timeline_v2": {"timeline": {"instructions": []}}}}
    raise AssertionError("Unexpected API boundary: " + kind)


cookies.Popen_communicate = fake_security
cookies._get_mac_keyring_password = fake_key
cookies.load_cookies = fake_load
twitter.TwitterAPI._call = fake_api_call
source = (Path(__file__).resolve().parent.parent /
          "Sources/ClipBoxCore/Engines/GalleryBridge.swift").read_text()


def raw(name):
    return re.search(r"static let " + name + r' = #"""\n(.*?)\n"""#', source, re.S).group(1)


spec = ["chrome", None, None, None, ".x.com"]
if mode == "identity":
    import contextlib
    output = io.StringIO()
    sys.argv = ["fixture", "", json.dumps(spec)]
    with contextlib.redirect_stdout(output):
        exec(compile("\n".join(raw(n) for n in ("authPrelude", "identityFunction")) +
                     "\nimport json,sys\nresult = clipbox_identity(json.loads(sys.argv[2]))\n" +
                     "sys.stdout.write(json.dumps(result))",
                     "<synthetic-identity>", "exec"), {})
    proof = json.loads(output.getvalue())
    assert proof["serverVerified"] and proof["serverUserID"] == "424242", proof
    assert calls.count("UserByRestId") == 1 and "Likes" not in calls and "Bookmarks" not in calls, calls
else:
    sys.stdin = io.StringIO(json.dumps({
        "pageMode": True, "expectedOwnerID": "424242"}))
    sys.argv = ["fixture", "", "--config-ignore", "--no-input", "--no-colors",
                "--no-postprocessors", "--dump-json", "-o",
                "extractor.twitter.cookies=" + json.dumps(spec),
                "-o", "extractor.cookies-update=false", "-o", "cache.file=null",
                "https://x.com/ExampleUser/likes", "https://x.com/i/bookmarks"]
    try:
        exec(compile("\n".join(raw(n) for n in ("authPrelude", "scriptBody")),
                     "<synthetic-list>", "exec"), {})
    except SystemExit as exc:
        assert exc.code in (0, None), exc.code
    assert calls.count("Likes") == 1 and calls.count("Bookmarks") == 1, calls
    assert "UserByRestId" not in calls, calls
assert calls.count("load") == calls.count("keychain") == calls.count("security") == 1, calls
print("gallery-dl", mode, ": one synthetic cookie load and one security command.")
