import Foundation

/// Fetches YouTube's captions for a finished download.
///
/// Runs after the video is in the library rather than as part of the download:
/// captions are a nice-to-have, and a video with none -- or a caption fetch
/// that fails -- must not affect the download that already succeeded.
enum SubtitleFetcher {
    struct Result {
        /// Path relative to `Paths.library`, as LibraryItem stores it.
        var relativePath: String
        var language: String?
        /// "subtitles" for human captions, "automatic" for generated ones.
        var kind: String?
    }

    /// Why no file came back, in words the app can show. A video with no
    /// captions is the common case and is not a failure, but saying nothing
    /// at all makes it indistinguishable from a broken fetch.
    enum Outcome {
        case saved(Result)
        case noneOffered
        case onlyOtherLanguages([String])
        case failed(String)
        case unavailable

        var message: String {
            switch self {
            case .saved(let result):
                let kind = result.kind == "automatic" ? "automatic captions" : "subtitles"
                return "Saved \(kind)\(result.language.map { " (\($0))" } ?? "")."
            case .noneOffered:
                return "This video has no captions of any kind."
            case .onlyOtherLanguages(let languages):
                let list = languages.prefix(8).joined(separator: ", ")
                return "No captions in your language. This video offers: \(list)."
            case .failed(let message):
                return "Couldn't fetch subtitles: \(message)"
            case .unavailable:
                return "This build has no bundled yt-dlp, so captions can't be fetched."
            }
        }
    }

    /// - Parameter stem: the saved video's filename without its extension.
    ///   yt-dlp appends the language and format itself.
    static func fetch(sourceURL: String, stem: String, language: String) async -> Result? {
        if case .saved(let result) = await outcome(sourceURL: sourceURL, stem: stem, language: language) {
            return result
        }
        return nil
    }

    static func outcome(sourceURL: String, stem: String, language: String) async -> Outcome {
        guard EmbeddedYTDLPResolver.isAvailable else { return .unavailable }

        let fullStem = Paths.library.appendingPathComponent(stem).path

        let json: String? = await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                let value = try? YTDLPBridge.shared.subtitlesJSON(
                    forURL: sourceURL, destinationStem: fullStem, language: language)
                continuation.resume(returning: value)
            }
        }

        guard let json,
              let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .failed("yt-dlp returned something unreadable.") }

        if let message = parsed["error"] as? String {
            return .failed(message)
        }

        // A video with no captions reports a null path, not an error.
        guard let path = parsed["subtitles"] as? String else {
            let available = parsed["available"] as? [String: Any]
            let offered = ((available?["subtitles"] as? [String]) ?? [])
                + ((available?["automatic"] as? [String]) ?? [])
            return offered.isEmpty
                ? .noneOffered
                : .onlyOtherLanguages(Array(Set(offered)).sorted())
        }

        let filename = URL(fileURLWithPath: path).lastPathComponent
        return .saved(Result(
            relativePath: filename,
            language: parsed["language"] as? String,
            kind: parsed["kind"] as? String
        ))
    }
}
