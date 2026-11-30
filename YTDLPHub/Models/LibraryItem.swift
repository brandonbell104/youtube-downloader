import Foundation

/// A finished download.
struct LibraryItem: Codable, Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var title: String
    var videoID: String?
    var sourceURL: String?
    var channel: String?
    /// Path relative to `Paths.library` — see the note there about container
    /// paths changing between installs.
    var relativePath: String
    var remoteThumbnail: URL?
    var duration: Double?
    var fileSize: Int64?
    var addedAt: Date = Date()
    var isAudioOnly: Bool = false
    var qualityLabel: String?

    // Everything below is optional rather than defaulted: a synthesised
    // Decodable throws on a missing key, and library.json holds entries
    // written before these existed.

    /// Seconds into the video where playback last stopped, so it can be
    /// picked up again. Cleared once the end is reached.
    var resumePosition: Double?
    var lastPlayedAt: Date?
    /// Subtitle file saved beside the video, relative to `Paths.library`.
    var subtitlePath: String?
    /// Language of that subtitle file, for display.
    var subtitleLanguage: String?
    /// Set when finishing the download had to correct something the user
    /// would otherwise discover by watching, such as a file that claimed to
    /// be twice as long as the video.
    var note: String?

    var fileURL: URL { Paths.libraryURL(for: relativePath) }

    var exists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    var formattedDuration: String? {
        guard let duration, duration > 0 else { return nil }
        return Formatters.duration(seconds: duration)
    }

    var formattedSize: String? { Formatters.bytes(fileSize) }

    var subtitleURL: URL? {
        subtitlePath.map { Paths.libraryURL(for: $0) }
    }

    var hasSubtitles: Bool {
        guard let url = subtitleURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Where to start playing. Ignores a position at the very start or within
    /// the last half minute, where resuming is more annoying than helpful.
    var resumeTarget: Double? {
        guard let resumePosition, resumePosition > 10 else { return nil }
        guard let duration, duration > 0 else { return resumePosition }
        guard resumePosition < duration - 30 else { return nil }
        return resumePosition
    }

    var watchedFraction: Double? {
        guard let duration, duration > 0, let resumePosition else { return nil }
        return min(max(resumePosition / duration, 0), 1)
    }

    var subtitle: String {
        let parts = [channel, qualityLabel, formattedDuration, formattedSize].compactMap { $0 }
        return parts.joined(separator: " · ")
    }
}
