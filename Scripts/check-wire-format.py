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


def check_clients() -> None:
    """Compare InnerTubeClient.swift against yt-dlp's own PO token policy.

    YouTube demands a proof-of-origin token for most client identities and
    answers HTTP 403 without one. Which clients are exempt changes every few
    weeks, and yt-dlp tracks it in GVS_PO_TOKEN_POLICY -- so that table, from
    the yt-dlp actually vendored into this build, is the authority here rather
    than anything hardcoded in this script. A client going token-gated is then
    a CI failure instead of a download that fails only on a device.
    """
    sys.path.insert(0, str(ROOT / "Vendor/python-packages"))
    try:
        from yt_dlp.extractor.youtube._base import INNERTUBE_CLIENTS
    except Exception as exc:  # noqa: BLE001
        message = f"yt-dlp is not importable, so client policy was not checked ({exc})"
        if "--require-ytdlp" in sys.argv:
            check(False, "yt-dlp available for the client policy check", message)
        else:
            print(f"  skipped  {message}")
            print("           (run after Scripts/fetch-python.sh, or pass --require-ytdlp)")
        return

    # Importing the extractor table is not enough on its own: YoutubeDL pulls
    # in more of yt_dlp.update at construction time than at import time, and
    # fetch-python.sh replaces that module with a stub. Check what the app
    # actually does. This runs even when the Vendor cache hits and the fetch
    # script is skipped.
    try:
        from yt_dlp import YoutubeDL
        with YoutubeDL({"quiet": True, "no_warnings": True, "skip_download": True}):
            pass
        check(True, "vendored yt-dlp constructs a YoutubeDL")
    except Exception as exc:  # noqa: BLE001
        check(False, "vendored yt-dlp constructs a YoutubeDL",
              f"{exc} -- the self-update stub in fetch-python.sh is probably missing a name")

    def https_policy(client: dict):
        for protocol, policy in (client.get("GVS_PO_TOKEN_POLICY") or {}).items():
            if getattr(protocol, "name", "") == "HTTPS":
                return policy
        return None

    swift = (ROOT / "YTDLPHub/Services/InnerTube/InnerTubeClient.swift").read_text()
    # deviceMake too: tv_samsung and tv_downgraded share a clientName and
    # clientVersion and differ only by device, so without it the report names
    # whichever happens to come first.
    declared = re.findall(
        r'clientName:\s*"([^"]+)",\s*'
        r'clientVersion:\s*"([^"]+)",.*?'
        r'deviceMake:\s*(?:"([^"]+)"|nil)', swift, re.S)
    check(bool(declared), "InnerTubeClient.swift declares clients")

    for name, version, make in declared:
        def context(c: dict) -> dict:
            return c.get("INNERTUBE_CONTEXT", {}).get("client", {}) or {}

        candidates = [
            key for key, c in INNERTUBE_CLIENTS.items()
            if context(c).get("clientName") == name
            and context(c).get("clientVersion") == version]
        match = next(
            (k for k in candidates if context(INNERTUBE_CLIENTS[k]).get("deviceMake") == (make or None)),
            candidates[0] if candidates else None)
        # An unknown pair means the version string has gone stale, which is
        # the other way this extractor rots.
        if match is None:
            known = sorted({
                str(context(c).get("clientVersion"))
                for c in INNERTUBE_CLIENTS.values()
                if context(c).get("clientName") == name})
            check(False, f"{name} {version} matches a current yt-dlp client",
                  f"yt-dlp has {name} at {known or 'no such client'}")
            continue

        policy = https_policy(INNERTUBE_CLIENTS[match])
        required = getattr(policy, "required", False)
        check(not required, f"{name} {version} ({match}) needs no PO token over HTTPS",
              "yt-dlp marks this client as requiring one; googlevideo will answer 403")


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
print("Library additions keep older saved data readable:")

item = (ROOT / "YTDLPHub/Models/LibraryItem.swift").read_text()
# library.json holds entries written before these fields existed, and a
# synthesised Decodable throws on a missing key rather than defaulting.
for field in ("resumePosition", "lastPlayedAt", "subtitlePath", "subtitleLanguage"):
    check(re.search(rf"var {field}: \w+\?", item) is not None,
          f"LibraryItem.{field} is optional",
          "a non-optional would fail to decode an existing library")

collection = (ROOT / "YTDLPHub/Models/LibraryCollection.swift").read_text()
check("struct LibraryCollection" in collection,
      "the collection type is not called Collection",
      "that name is Swift's own protocol and shadowing it breaks generics")

store = (ROOT / "YTDLPHub/Services/LibraryStore.swift").read_text()
check("private func forget(" in store and store.count("forget(") >= 3,
      "deleting an item removes it from every collection")
check("abs(previous - seconds) >= 1" in store,
      "the resume point is only written when it moves",
      "otherwise every playback tick rewrites the whole library file")

player = (ROOT / "YTDLPHub/Views/PlayerView.swift").read_text()
# Subtitles were unfindable: the button only rendered when cues existed, so
# a video without them showed nothing and explained nothing.
controls_src = re.search(r"private var controlsLayer.*?\n    \}", player, re.S)
check(controls_src is not None and "if !cues.isEmpty {" not in controls_src.group(0),
      "the captions button is always rendered",
      "hiding it leaves nothing to find and no way to tell off from absent")
check("No subtitles were downloaded" in player,
      "and says so when a video has none")
settings_src = (ROOT / "YTDLPHub/Services/AppSettings.swift").read_text()
check("Key.subtitlesOnByDefault) as? Bool ?? true" in settings_src,
      "subtitles start visible when a video has them")
check("playbackSpeed" not in settings_src and "playbackSpeed" not in player,
      "the speed control is gone, as asked")
library_src = (ROOT / "YTDLPHub/Views/LibraryView.swift").read_text()
# The doubled-duration file is gigabytes and cannot be sent anywhere; its
# timing data is a few lines of text.
diagnostics = (ROOT / "YTDLPHub/Services/MediaDiagnostics.swift").read_text()
check("formatDescriptions" in diagnostics and "timeRange" in diagnostics,
      "file diagnostics report the timing a duration bug lives in")
check("Copy file diagnostics" in library_src,
      "and the library can put them on the clipboard")
settings_view = (ROOT / "YTDLPHub/Views/SettingsView.swift").read_text()
# Two bugs have now been investigated against a build predating their fix.
check("CFBundleVersion" in settings_view,
      "Settings shows the build number")
check("subtitleOutcome" in library_src,
      "a caption fetch always says what happened",
      "silence made a video with no captions look like a broken fetch")
bridge_src = (ROOT / "Scripts/ytdlp_bridge.py").read_text()
check("_pick_subtitle_track" in bridge_src and '"available"' in bridge_src,
      "and reports which languages the video does offer")
check("watchedFraction" in library_src and ".red" in library_src,
      "the library row shows how far through a video you are")
check("max(8, proxy.size.width * watched)" in library_src,
      "with a floor so barely-started reads as started",
      "a couple of pixels of red is indistinguishable from none")
check("Get subtitles" in library_src,
      "subtitles can be fetched for a download that already exists",
      "otherwise anything downloaded earlier would need downloading again")
check("clearPlaybackPosition" in player,
      "finishing a video forgets its resume point")
check("isDismissDrag" in player and "simultaneousGesture" in player,
      "the player can be swiped down to close")
# A plain vertical test would let a sloped scrub throw the player away.
check("abs(translation.width) * 1.5" in player,
      "and a sloped scrub does not trigger it")
# These used to sit top-right, on top of AVKit's volume and routing controls.
controls = re.search(r"private var controlsLayer.*?\n    \}", player, re.S)
check(controls is not None, "the player has its own control row")
button_row = re.search(r"HStack\(spacing: 20\).*?\n            \}", player, re.S)
check(button_row is not None and button_row.group(0).count("Spacer()") == 2,
      "which is centred, clear of AVKit's controls in both corners",
      "a Spacer on each side; one side only would push it into a corner")

coordinator_text = (ROOT / "YTDLPHub/Services/DownloadCoordinator.swift").read_text()
# Captions are a nice-to-have; a video without them must not disturb a
# download that already succeeded.
check(coordinator_text.index("library.add(item)") < coordinator_text.index("fetchSubtitles("),
      "subtitles are fetched after the download is in the library")

print()
print("Format choice matches what AVFoundation and the viewer can actually use:")

for relative in ("Scripts/ytdlp_bridge.py", "Server/ytdlp_hub_server.py"):
    keys = format_keys(ROOT / relative)
    check("language_preference" in keys, f"{relative} keeps language_preference",
          "without it, dubbed audio can outrank the original on bitrate")

option = (ROOT / "YTDLPHub/Models/StreamOption.swift").read_text()
muxable = re.search(r"var isMuxable: Bool \{(.*?)\n    \}", option, re.S)
check(muxable is not None, "StreamOption defines isMuxable")
# A container-only test accepts AV1 in .mp4, which AVFoundation cannot carry
# through a remux -- the merge then yields a movie with no video track.
check(muxable is not None and "avc1" in muxable.group(1),
      "it tests the codec, not just the container",
      "YouTube ships AV1 in .mp4, so the container alone proves nothing")
check(muxable is not None and "mp4a" in muxable.group(1),
      "and requires AAC for audio")

selector = (ROOT / "YTDLPHub/Services/StreamSelector.swift").read_text()
check("languagePreference" in selector,
      "audio is chosen by language before bitrate")
check("degradedFromVideo: true" in selector,
      "falling back to audio-only is recorded, not silent")

plan = (ROOT / "YTDLPHub/Models/DownloadPlan.swift").read_text()
# jobs.json holds plans written before this field existed, and a synthesised
# Decodable throws on a missing key rather than using a default.
check(re.search(r"var degradedFromVideo: Bool\?", plan) is not None,
      "that flag is optional, so saved jobs still decode")

job = (ROOT / "YTDLPHub/Models/DownloadJob.swift").read_text()
check("degradedFromVideo == true" in job,
      "and the download says so instead of looking broken")

print()
print("yt-dlp can fetch the bytes itself:")

bridge = (ROOT / "Scripts/ytdlp_bridge.py").read_text()
check("def download(" in bridge, "ytdlp_bridge exposes download()")
check('"noprogress": True' in bridge,
      "it draws no progress bar", "there is no console inside an app")
check('"postprocessors": []' in bridge,
      "it runs no post-processing", "merging stays in AVFoundation; ffmpeg cannot be spawned")

option = (ROOT / "YTDLPHub/Models/StreamOption.swift").read_text()
check("var sourceURL: String?" in option, "StreamOption carries its origin page")

info = (ROOT / "YTDLPHub/Services/YTDLPInfo.swift").read_text()
check("streams[index].sourceURL = origin" in info,
      "yt-dlp-resolved streams are tagged with it")

innertube = (ROOT / "YTDLPHub/Services/InnerTube/InnerTubeResolver.swift").read_text()
stream_literal = re.search(r"return StreamOption\((.*?)\n        \)", innertube, re.S)
check(stream_literal is not None, "InnerTubeResolver builds a StreamOption")
check(stream_literal is not None and "sourceURL" not in stream_literal.group(1),
      "the built-in extractor leaves it unset",
      "its ids are itags, not yt-dlp format ids, so it must not route to yt-dlp")

downloader = (ROOT / "YTDLPHub/Services/BackgroundDownloader.swift").read_text()
check("let source = stream.sourceURL" in downloader,
      "the downloader routes to yt-dlp only for tagged streams")
# Downloading runs its own extraction, so a format id captured at resolve
# time may not be in that set; a bare id then fails outright.
check("stream.formatSelector" in downloader,
      "and asks for a format by description, not a bare id")
check("bestvideo[vcodec^=avc1][ext=mp4]" in option
      and "bestaudio[ext=m4a]" in option,
      "whose fallbacks keep the codecs the merge needs")
# The screen has to stay awake for the merge as well as the transfer: a
# lock released when the last byte lands lets the phone sleep during
# finalizing and loses the whole download at the last step.
wake = (ROOT / "YTDLPHub/Services/ScreenWakeLock.swift").read_text()
check("isIdleTimerDisabled = !holders.isEmpty" in wake,
      "the screen is awake exactly while something holds the lock",
      "an unconditional idle timer would stop the phone ever sleeping")
check("ScreenWakeLock.shared.acquire" in downloader,
      "transfers hold the wake lock")
coordinator = (ROOT / "YTDLPHub/Services/DownloadCoordinator.swift").read_text()
check("ScreenWakeLock.shared.acquire" in coordinator
      and "ScreenWakeLock.shared.release" in coordinator,
      "and so does merging, which runs after them")

merger = (ROOT / "YTDLPHub/Services/MediaMerger.swift").read_text()
# Clamping the two tracks to each other does not help when both files claim
# the same wrong length, which is what a 2.5 hour video arriving as 5 hours
# turned out to be. The extractor's duration is independent of the bytes.
check("func resolveDuration" in merger,
      "an implausible file duration is corrected against the extractor's")
check("expectedDuration" in merger and merger.count("expectedDuration") >= 3,
      "both the merge and the single-file path take that duration")
check("minimumOvershoot" in merger and "tolerance" in merger,
      "with a tolerance, so a healthy file is never trimmed")
coordinator_src = (ROOT / "YTDLPHub/Services/DownloadCoordinator.swift").read_text()
check("expectedDuration: expected" in coordinator_src,
      "and the coordinator supplies it")
swift_sources = [q for q in (ROOT / "YTDLPHub").rglob("*.swift")]
trimmed_text = [
    q.relative_to(ROOT).as_posix() for q in swift_sources
    if "Trimmed to" in q.read_text()
]
check(not trimmed_text,
      "no video carries a 'trimmed' label",
      f"still produced by {trimmed_text}")
library_view = (ROOT / "YTDLPHub/Views/LibraryView.swift").read_text()
check("item.note" not in library_view,
      "and kept off the library row, as asked")
player_src = (ROOT / "YTDLPHub/Views/PlayerView.swift").read_text()
check("xmark.circle" not in player_src,
      "the full-screen player has no close button, as asked",
      "swiping down is the way out")
check("controlsVisible" in player_src and "scheduleHide" in player_src,
      "and its caption button hides with the other controls")
check("hasPlayed" in player_src and "timeControlStatus == .playing" in player_src,
      "the hide timer starts when playback does, as AVKit's own does",
      "starting it on appear desynced the two for the whole session")
check("controlsVisible ? 96 : 24" in player_src,
      "subtitles drop to the bottom when the transport bar is hidden")
# Inserting the asset's full duration for video while clamping only audio
# turned a 2.5 hour download into 5 hours of silent tail.
check("min(videoRange.duration, audioRange.duration)" in merger,
      "the merge clamps both tracks to their common range")
check(merger.count("duration: duration") == 2,
      "and inserts that same range for each",
      "a longer video range is what produced the silent second half")

check('"continuedl": False' in bridge,
      "downloads never resume a leftover .part",
      "resuming one against a different URL yields a file longer than the video")
check("requestCancelOfDownload(to:" in downloader,
      "cancelling a job cancels its yt-dlp transfer")

print()
print("Built-in extractor impersonates clients googlevideo serves without a token:")
check_clients()

print()
if FAILURES:
    for failure in FAILURES:
        print(f"::error::{failure}")
    print(f"\n{len(FAILURES)} check(s) failed.")
    sys.exit(1)
print("Headers survive the wire format end to end.")
