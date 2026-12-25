import Foundation

/// A single downloadable rendition of a video.
///
/// YouTube serves three shapes: *progressive* files that already contain both
/// tracks (capped at 360p/720p), and separate *adaptive* video-only and
/// audio-only files that have to be muxed back together after downloading.
struct StreamOption: Codable, Identifiable, Hashable {
    enum Kind: String, Codable {
        case progressive
        case videoOnly
        case audioOnly
    }

    var id: String
    var url: URL
    var kind: Kind
    /// File extension we should write, derived from the MIME type.
    var container: String
    var mimeType: String?
    var codecs: String?
    var height: Int?
    var width: Int?
    var fps: Int?
    var bitrate: Int?
    var contentLength: Int64?
    var qualityLabel: String?
    var audioSampleRate: Int?
    /// Headers the media host expects on the download request.
    ///
    /// YouTube ties a media URL to the client that asked for it, so a URL
    /// obtained as the iPhone app is refused with HTTP 403 when fetched with a
    /// desktop browser's User-Agent. yt-dlp sets these per format for exactly
    /// this reason; the built-in extractor fills them from the client identity
    /// it impersonated. Optional so that jobs persisted before this existed
    /// still decode.
    var headers: [String: String]?
    /// The page this stream came from, set only when yt-dlp resolved it.
    ///
    /// Presence is the signal that `id` is a yt-dlp format id and that yt-dlp
    /// can therefore be asked to fetch this stream itself. The built-in
    /// extractor leaves it nil, so its streams always go through URLSession.
    var sourceURL: String?
    /// BCP-47 code of this rendition's audio, when it has any.
    var language: String?
    /// yt-dlp's ranking of that language: 10 is the video's original audio,
    /// 5 the default for the viewer, lower for dubs. Nil from the built-in
    /// extractor, which does not expose alternate audio tracks.
    var languagePreference: Int?

    var hasVideo: Bool { kind != .audioOnly }
    var hasAudio: Bool { kind != .videoOnly }

    /// Whether AVFoundation can carry these tracks through a passthrough
    /// remux: H.264 video and AAC audio, in an MPEG-4 container.
    ///
    /// The container alone is not enough to decide this. YouTube ships AV1 in
    /// .mp4 just as it ships H.264, so a container-only test accepts a file
    /// AVFoundation cannot use, and the merge then yields a movie with no
    /// video track rather than an error. The codec is the thing that matters.
    var isMuxable: Bool {
        guard container == "mp4" || container == "m4a" else { return false }
        // Nil codecs means the resolver did not say; the container is then the
        // only evidence available, so take it.
        guard let codecs = codecs?.lowercased(), !codecs.isEmpty else { return true }
        if hasVideo, !(codecs.contains("avc1") || codecs.contains("h264")) { return false }
        if hasAudio, !(codecs.contains("mp4a") || codecs.contains("aac")) { return false }
        return true
    }

    /// What to ask yt-dlp for when fetching this stream.
    ///
    /// The exact format id first, then an equivalent described by its
    /// properties. Resolving and downloading are two separate extractions,
    /// and the format set can differ between them -- a different client, or
    /// simply YouTube offering something else a moment later -- at which
    /// point a bare id is not found and the download fails outright. The
    /// fallbacks keep the constraints that matter: H.264 and AAC in MPEG-4,
    /// so whatever is substituted can still be merged.
    var formatSelector: String {
        let ceiling = height.map { "[height<=\($0)]" } ?? ""
        switch kind {
        case .videoOnly:
            return "\(id)/bestvideo\(ceiling)[vcodec^=avc1][ext=mp4]/bestvideo[vcodec^=avc1][ext=mp4]"
        case .audioOnly:
            return "\(id)/bestaudio[acodec^=mp4a][ext=m4a]/bestaudio[ext=m4a]"
        case .progressive:
            return "\(id)/best\(ceiling)[vcodec^=avc1][acodec^=mp4a][ext=mp4]/best[ext=mp4]"
        }
    }

    /// True when this carries the video's own audio rather than a dub.
    var isOriginalLanguage: Bool { (languagePreference ?? 0) >= 10 }

    var isAVPlayable: Bool { isMuxable }

    var displayLabel: String {
        switch kind {
        case .audioOnly:
            let rate = bitrate.map { "\($0 / 1000) kbps" }
            return ["Audio", container.uppercased(), rate].compactMap { $0 }.joined(separator: " · ")
        case .videoOnly, .progressive:
            let resolution = qualityLabel ?? height.map { "\($0)p" } ?? "Video"
            let fpsText = (fps ?? 0) > 30 ? "\(fps!)fps" : nil
            let kindText = kind == .progressive ? "with audio" : nil
            return [resolution, fpsText, container.uppercased(), kindText]
                .compactMap { $0 }
                .joined(separator: " · ")
        }
    }

    var formattedSize: String? { Formatters.bytes(contentLength) }
}
