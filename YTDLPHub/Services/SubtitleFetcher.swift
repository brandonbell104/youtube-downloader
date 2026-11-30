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
    }

    /// - Parameter stem: the saved video's filename without its extension.
    ///   yt-dlp appends the language and format itself.
    static func fetch(sourceURL: String, stem: String, language: String) async -> Result? {
        guard EmbeddedYTDLPResolver.isAvailable else { return nil }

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
        else { return nil }

        // A video with no captions reports a null path, not an error.
        guard let path = parsed["subtitles"] as? String else { return nil }

        let filename = URL(fileURLWithPath: path).lastPathComponent
        return Result(relativePath: filename, language: parsed["language"] as? String)
    }
}
