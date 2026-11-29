#!/usr/bin/env python3
"""Check that per-format HTTP headers survive the whole resolver wire format.

A media URL from YouTube is tied to the client that requested it: fetch an
iPhone-client URL with a desktop browser's User-Agent and googlevideo answers
403. yt-dlp therefore computes `http_headers` for every format (YoutubeDL.py,
`fmt['http_headers'] = self._calc_headers(...)`), and the app has to carry them
through to the download request.

Every link in that chain is a separate file, and dropping the headers anywhere
produces a build that resolves perfectly and then fails only at download time,
on device. That is expensive to discover, so it is checked here instead.

No network and no Xcode: safe to run anywhere.
"""

from __future__ import annotations

import ast
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FAILURES: list[str] = []


def check(ok: bool, description: str, detail: str = "") -> None:
    if ok:
        print(f"  ok       {description}")
    else:
        print(f"  FAILED   {description}")
        FAILURES.append(f"{description}{f': {detail}' if detail else ''}")


def format_keys(path: Path) -> list[str]:
    """Read FORMAT_KEYS out of a Python producer without importing it."""
    tree = ast.parse(path.read_text(), str(path))
    for node in ast.walk(tree):
        if isinstance(node, ast.Assign) and any(
            isinstance(t, ast.Name) and t.id == "FORMAT_KEYS" for t in node.targets
        ):
            return [
                el.value
                for el in node.value.elts
                if isinstance(el, ast.Constant) and isinstance(el.value, str)
            ]
    return []


print("Producers (Python) project http_headers:")
for relative in ("Scripts/ytdlp_bridge.py", "Server/ytdlp_hub_server.py"):
    keys = format_keys(ROOT / relative)
    check(bool(keys), f"{relative} declares FORMAT_KEYS")
    check("http_headers" in keys, f"{relative} keeps http_headers", f"has {keys}")

print()
print("Consumer (Swift) decodes and forwards them:")

info = (ROOT / "YTDLPHub/Services/YTDLPInfo.swift").read_text()
check('case httpHeaders = "http_headers"' in info,
      "YTDLPInfo maps http_headers to httpHeaders")
check(re.search(r"headers:\s*httpHeaders", info) is not None,
      "YTDLPInfo passes them into StreamOption")

option = (ROOT / "YTDLPHub/Models/StreamOption.swift").read_text()
check(re.search(r"var headers:\s*\[String:\s*String\]\?", option) is not None,
      "StreamOption has an optional headers field",
      "optional so jobs persisted before this still decode")

resolver = (ROOT / "YTDLPHub/Services/InnerTube/InnerTubeResolver.swift").read_text()
check("mediaHeaders(for: client)" in resolver,
      "InnerTube streams carry the impersonated client's headers")

downloader = (ROOT / "YTDLPHub/Services/BackgroundDownloader.swift").read_text()
check("stream.headers" in downloader,
      "BackgroundDownloader applies the stream's headers")
check(re.search(r"for \(field, value\) in stream\.headers.*\n\s*request\.setValue\(value", downloader) is not None,
      "it sets them on the request")
# The whole point is that the stream's agent beats the built-in one.
applies = downloader.index("for (field, value) in stream.headers")
fallback = downloader.index('request.setValue(Self.fallbackUserAgent, forHTTPHeaderField: "User-Agent")')
check(fallback < applies,
      "the built-in User-Agent is only a fallback, set before the overrides")

print()
if FAILURES:
    for failure in FAILURES:
        print(f"::error::{failure}")
    print(f"\n{len(FAILURES)} check(s) failed.")
    sys.exit(1)
print("Headers survive the wire format end to end.")
