"""In-process bridge between the app and yt-dlp.

Copied into the bundled `python-packages` directory by `Scripts/fetch-python.sh`
and imported by `YTDLPBridge.m` through the embedded CPython runtime.

Two rules shape this module:

* **Never raise.** Exceptions crossing the C boundary lose their message, so
  every entry point returns a JSON string and reports problems as an `error`
  key. The Swift side treats that as a resolve failure.
* **Never write to the bundle.** The app bundle is read-only on iOS, so
  bytecode caching, yt-dlp's own cache, and archive files are all disabled.

The payload shape matches `Server/ytdlp_hub_server.py` so that the embedded and
remote resolvers decode through the same Swift type.
"""

from __future__ import annotations

# First, and before anything that might pull in a binary module: the standard
# library's extension modules live in frameworks here, not on sys.path, and
# this installs the import hook that finds them. See ytdlphub_bootstrap.py.
import ytdlphub_bootstrap  # noqa: F401

import json
import os

INFO_KEYS = (
    "id",
    "title",
    "channel",
    "uploader",
    "duration",
    "thumbnail",
    "webpage_url",
    "is_live",
)

FORMAT_KEYS = (
    "format_id",
    "url",
    "ext",
    "vcodec",
    "acodec",
    "height",
    "width",
    "fps",
    "tbr",
    "abr",
    "filesize",
    "filesize_approx",
    "format_note",
    "asr",
    "protocol",
    # yt-dlp computes these per format in process_video_result (YoutubeDL.py,
    # fmt['http_headers'] = self._calc_headers(...)) and they carry the
    # User-Agent of whichever client it impersonated to get the URL. Dropping
    # them means the app fetches an iPhone-client URL with a desktop browser's
    # User-Agent, which googlevideo answers with HTTP 403.
    "http_headers",
    # YouTube serves dubbed audio as separate formats. Without these, picking
    # audio by bitrate alone can hand back a language the viewer did not ask
    # for. yt-dlp marks the original track language_preference 10 and the
    # default 5.
    "language",
    "language_preference",
)


def _prepare_certificates() -> None:
    """Point OpenSSL at a CA bundle.

    iOS has no /etc/ssl, so Python's default certificate lookup finds nothing
    and every HTTPS request fails verification. certifi ships its own bundle;
    `fetch-python.sh` installs it alongside yt-dlp.
    """
    try:
        import certifi
    except ImportError:
        return
    where = certifi.where()
    os.environ.setdefault("SSL_CERT_FILE", where)
    os.environ.setdefault("REQUESTS_CA_BUNDLE", where)


def _options() -> dict:
    return {
        "quiet": True,
        "no_warnings": True,
        "noplaylist": True,
        "skip_download": True,
        "no_color": True,
        # The bundle is read-only, and there is no ffmpeg to check for.
        "cachedir": False,
        "check_formats": False,
    }


def resolve(url: str) -> str:
    """Return metadata and direct media URLs for `url`, as a JSON string."""
    _prepare_certificates()

    try:
        from yt_dlp import YoutubeDL
    except Exception as exc:  # noqa: BLE001 - surfaced to the user verbatim
        return json.dumps({"error": "The bundled yt-dlp could not be loaded: %s" % exc})

    try:
        with YoutubeDL(_options()) as ydl:
            info = ydl.sanitize_info(ydl.extract_info(url, download=False))
    except Exception as exc:  # noqa: BLE001 - yt-dlp raises many error types
        message = str(exc)
        if message.startswith("ERROR: "):
            message = message[len("ERROR: "):]
        return json.dumps({"error": message})

    if not info:
        return json.dumps({"error": "yt-dlp found nothing behind that link."})

    # A playlist link resolves to its first entry rather than failing.
    if info.get("_type") == "playlist":
        entries = [entry for entry in (info.get("entries") or []) if entry]
        if not entries:
            return json.dumps({"error": "That playlist has no playable entries."})
        info = entries[0]

    payload = {key: info.get(key) for key in INFO_KEYS}
    payload["formats"] = [
        {key: fmt.get(key) for key in FORMAT_KEYS}
        for fmt in (info.get("formats") or [])
        if fmt.get("url")
    ]
    return json.dumps(payload)


def download(url: str, format_selector: str, destination: str) -> str:
    """Fetch one format to `destination`, using yt-dlp's own downloader.

    The app normally resolves with yt-dlp and transfers with a background
    URLSession, which survives the app being suspended or killed. That split
    has a cost: the request that fetches the bytes is not the one yt-dlp would
    have sent, and googlevideo can refuse it. Here yt-dlp does the whole job in
    the session that did the extraction, with its own cookies, headers and
    retries.

    The trade is that this transfer dies if iOS suspends the app, so the caller
    keeps the screen awake and treats it as foreground-only.

    One format per call and no post-processing: merging stays in AVFoundation,
    because yt-dlp would want to spawn ffmpeg and iOS does not allow it.

    Cancellation is a sentinel file next to the destination rather than a flag,
    because the interpreter lock is held for the whole download and no other
    call can get in to set one.
    """
    _prepare_certificates()

    try:
        from yt_dlp import YoutubeDL
    except Exception as exc:  # noqa: BLE001
        return json.dumps({"error": "The bundled yt-dlp could not be loaded: %s" % exc})

    cancel_marker = destination + ".cancel"

    class Cancelled(Exception):
        pass

    def hook(status: dict) -> None:
        if os.path.exists(cancel_marker):
            raise Cancelled()

    options = _options()
    options.update({
        "skip_download": False,
        # A selector, not a bare id. This call runs its own extraction, so an
        # id captured when the video was resolved may no longer be in the
        # format set; the selector carries fallbacks that keep the codec and
        # container the merge depends on.
        "format": format_selector,
        "outtmpl": destination,
        "overwrites": True,
        # No merging, no remuxing, no thumbnails: just the one file.
        "postprocessors": [],
        "writethumbnail": False,
        "writesubtitles": False,
        "progress_hooks": [hook],
        # quiet does not cover the progress bar, and there is no console to
        # draw it on inside an app.
        "noprogress": True,
        "consoletitle": False,
        "retries": 3,
        "fragment_retries": 3,
        # No resuming. These transfers cannot survive the app being suspended,
        # so there is nothing legitimate to resume into -- while a leftover
        # .part from an abandoned attempt, resumed against a different URL or
        # a server that ignores the range request, yields a file that is
        # longer than the video and wrong after the join.
        "continuedl": False,
    })

    # Same reason: start from nothing rather than trusting what is there.
    for stale in (destination, destination + ".part"):
        try:
            os.remove(stale)
        except OSError:
            pass

    try:
        with YoutubeDL(options) as ydl:
            ydl.download([url])
    except Cancelled:
        return json.dumps({"error": "cancelled", "cancelled": True})
    except Exception as exc:  # noqa: BLE001
        message = str(exc)
        if message.startswith("ERROR: "):
            message = message[len("ERROR: "):]
        return json.dumps({"error": message})
    finally:
        try:
            os.remove(cancel_marker)
        except OSError:
            pass

    if not os.path.exists(destination):
        return json.dumps({"error": "yt-dlp reported success but wrote no file."})

    return json.dumps({"path": destination, "bytes": os.path.getsize(destination)})


def _pick_subtitle_track(subtitles: dict, automatic: dict, language: str):
    """Choose which caption track to fetch.

    Returns (kind, language_code, track) or None. Separated out and free of
    network access so the choice can be tested directly.

    Human captions beat automatic ones. Within each, an exact language match
    beats a regional variant of it ("en-GB" for "en"), which beats anything
    else -- a video captioned only in another language is still better than
    no captions, and the caller is told which it got.
    """
    def best_language(available: dict):
        if not available:
            return None
        if language in available:
            return language
        prefix = language.split("-")[0].lower()
        variants = sorted(
            code for code in available
            if code.lower().split("-")[0] == prefix
        )
        if variants:
            return variants[0]
        return sorted(available)[0]

    for kind, available in (("subtitles", subtitles), ("automatic", automatic)):
        code = best_language(available)
        if code is None:
            continue
        tracks = [t for t in (available.get(code) or []) if t.get("url")]
        if not tracks:
            continue
        # vtt is what the player parses; anything else would need converting
        # and there is no ffmpeg here to do it.
        track = next((t for t in tracks if t.get("ext") == "vtt"), None)
        if track is None:
            continue
        return kind, code, track

    return None


def subtitles(url: str, destination_stem: str, language: str = "en") -> str:
    """Fetch one caption track as WebVTT, returning where it landed.

    Reads the caption list out of the extraction and fetches the chosen track
    itself, rather than asking yt-dlp to write the file. That is a little more
    code, but it means the result can say what was available and which track
    was taken -- and the first version of this returned nothing at all when it
    found nothing, which made "this video has no captions" indistinguishable
    from "the fetch is broken".

    Missing captions are not an error. Plenty of videos have none, and that
    must not disturb a download that already succeeded.
    """
    _prepare_certificates()

    try:
        from yt_dlp import YoutubeDL
    except Exception as exc:  # noqa: BLE001
        return json.dumps({"error": "The bundled yt-dlp could not be loaded: %s" % exc})

    options = _options()
    options.update({"writesubtitles": True, "writeautomaticsub": True})

    try:
        with YoutubeDL(options) as ydl:
            info = ydl.extract_info(url, download=False)
            if info and info.get("_type") == "playlist":
                entries = [e for e in (info.get("entries") or []) if e]
                info = entries[0] if entries else None
            if not info:
                return json.dumps({"error": "yt-dlp found nothing behind that link."})

            subs = info.get("subtitles") or {}
            autos = info.get("automatic_captions") or {}
            available = {
                "subtitles": sorted(subs),
                "automatic": sorted(autos),
            }

            chosen = _pick_subtitle_track(subs, autos, language)
            if chosen is None:
                # Said plainly, with what the video does offer, so the app can
                # explain itself instead of silently doing nothing.
                return json.dumps({"subtitles": None, "available": available})

            kind, code, track = chosen
            data = ydl.urlopen(track["url"]).read()

        if not data:
            return json.dumps({"subtitles": None, "available": available,
                               "error": "The caption track was empty."})

        path = "%s.%s.vtt" % (destination_stem, code)
        with open(path, "wb") as handle:
            handle.write(data)
    except Exception as exc:  # noqa: BLE001
        message = str(exc)
        if message.startswith("ERROR: "):
            message = message[len("ERROR: "):]
        return json.dumps({"error": message})

    return json.dumps({
        "subtitles": path,
        "language": code,
        "kind": kind,
        "available": available,
    })


def version() -> str:
    """Return the bundled yt-dlp version, as JSON.

    Imports what `resolve` imports, not just the version string. yt_dlp.version
    is a standalone module with no dependencies, so it loads happily even when
    YoutubeDL itself cannot -- which is exactly the state the app shipped in
    for several builds, with Settings showing a version number the whole time
    while every extraction silently fell through to the built-in resolver.
    """
    try:
        from yt_dlp import YoutubeDL
        from yt_dlp.version import __version__
        # Constructing it reaches code the bare import does not, including
        # plugin discovery, which is where the self-update stub was first
        # found wanting.
        with YoutubeDL(_options()):
            pass
    except Exception as exc:  # noqa: BLE001
        return json.dumps({"error": "yt-dlp is bundled but will not load: %s" % exc})
    return json.dumps({"version": __version__})
