import AVFoundation
import Foundation

enum MergeError: LocalizedError {
    case missingTrack(String)
    case exportUnavailable
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingTrack(let kind):
            return "The downloaded file had no \(kind) track."
        case .exportUnavailable:
            return "Couldn't start the media exporter."
        case .exportFailed(let message):
            return message
        }
    }
}

/// Stitches a video-only file and an audio-only file into one playable movie.
///
/// This is the job ffmpeg does on desktop. AVFoundation can do the same thing
/// for MPEG-4 tracks without re-encoding: the tracks are placed in a
/// composition and exported with the passthrough preset, so the operation is
/// a remux and runs at copy speed.
enum MediaMerger {
    /// What the merge had to do, when that is worth telling the user.
    struct Report: Equatable {
        /// Length the files claimed between them.
        var measured: Double
        /// Length actually written.
        var written: Double
        /// True when the files were longer than the video really is and were
        /// cut back to the extractor's figure.
        var corrected: Bool

        var note: String? {
            guard corrected else { return nil }
            return "Trimmed to \(Formatters.duration(seconds: written)) — the downloaded file claimed \(Formatters.duration(seconds: measured))"
        }
    }

    /// A file is treated as wrong, rather than merely imprecise, once it
    /// overshoots the known duration by this much. Normal files land within a
    /// frame or two, so this cannot fire on a healthy download.
    private static let tolerance = 1.05
    private static let minimumOvershoot: Double = 5

    /// Decides how long the output should be.
    ///
    /// `measured` is what the media files claim. `expected` is what the
    /// extractor said the video is, which is independent of the bytes and so
    /// survives a file whose own header is wrong -- the case that produced a
    /// 2.5 hour video as a 5 hour one with an empty second half. The claim is
    /// only overridden when it is implausible, never trimmed to taste.
    static func resolveDuration(measured: Double, expected: Double?) -> (duration: Double, corrected: Bool) {
        guard let expected, expected > 0 else { return (measured, false) }
        guard measured > expected * tolerance, measured - expected > minimumOvershoot else {
            return (measured, false)
        }
        return (expected, true)
    }

    @discardableResult
    static func mux(
        video videoURL: URL,
        audio audioURL: URL,
        into outputURL: URL,
        expectedDuration: Double? = nil
    ) async throws -> Report {
        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)

        guard let sourceVideo = try await videoAsset.loadTracks(withMediaType: .video).first else {
            throw MergeError.missingTrack("video")
        }
        guard let sourceAudio = try await audioAsset.loadTracks(withMediaType: .audio).first else {
            throw MergeError.missingTrack("audio")
        }

        // Use the tracks' own ranges, not the assets' durations, and take the
        // shorter of the two for both.
        //
        // A 2.5 hour download came back 5 hours long, the second half a frozen
        // frame with no sound. That is this calculation: video was inserted
        // for the asset's full reported duration while audio was clamped to
        // the shorter of the pair, so any overlong or mis-reported video track
        // became a silent tail. An asset's duration can exceed what its video
        // track actually contains -- a mis-written or partially resumed file
        // reports whatever its header claims -- and inserting that range
        // stretches the composition to match.
        //
        // Clamping both to the common range cannot produce a tail: the output
        // is as long as the shorter track and every frame of it has audio.
        let videoRange = try await sourceVideo.load(.timeRange)
        let audioRange = try await sourceAudio.load(.timeRange)
        let common = min(videoRange.duration, audioRange.duration)

        guard common.isValid, common.seconds > 0 else {
            throw MergeError.exportFailed("The downloaded files had no overlapping playable range.")
        }

        // Clamping the two tracks to each other is not enough when both files
        // claim the same wrong length, which is what happens here: the pair
        // agree on five hours for a two-and-a-half hour video and the merge
        // dutifully writes an empty second half. The extractor's duration does
        // not come from the bytes, so it is the one figure that survives that.
        let resolved = resolveDuration(measured: common.seconds, expected: expectedDuration)
        let duration = resolved.corrected
            ? CMTime(seconds: resolved.duration, preferredTimescale: common.timescale)
            : common

        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw MergeError.missingTrack("video")
        }
        try videoTrack.insertTimeRange(
            CMTimeRange(start: videoRange.start, duration: duration),
            of: sourceVideo,
            at: .zero
        )
        videoTrack.preferredTransform = try await sourceVideo.load(.preferredTransform)

        guard let audioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw MergeError.missingTrack("audio")
        }
        try audioTrack.insertTimeRange(
            CMTimeRange(start: audioRange.start, duration: duration),
            of: sourceAudio,
            at: .zero
        )

        try? FileManager.default.removeItem(at: outputURL)
        try await export(composition, to: outputURL)

        return Report(
            measured: common.seconds,
            written: duration.seconds,
            corrected: resolved.corrected
        )
    }

    /// Moves a single downloaded file into the library, trimming it first if
    /// it claims to be far longer than the video is.
    ///
    /// Progressive and audio-only downloads do not go through a composition,
    /// so a file with a wrong header would otherwise reach the library
    /// untouched. Re-exporting costs time, so it only happens when the file is
    /// implausible rather than merely imprecise.
    @discardableResult
    static func moveOrTrim(
        _ source: URL,
        to destination: URL,
        expectedDuration: Double? = nil
    ) async throws -> Report {
        let asset = AVURLAsset(url: source)
        let measured = (try? await asset.load(.duration).seconds) ?? 0
        let resolved = resolveDuration(measured: measured, expected: expectedDuration)

        guard resolved.corrected else {
            try move(source, to: destination)
            return Report(measured: measured, written: measured, corrected: false)
        }

        let composition = AVMutableComposition()
        let range = CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: resolved.duration, preferredTimescale: 600))
        try await composition.insertTimeRange(range, of: asset, at: .zero)

        try? FileManager.default.removeItem(at: destination)
        try await export(composition, to: destination)
        try? FileManager.default.removeItem(at: source)

        return Report(measured: measured, written: resolved.duration, corrected: true)
    }

    /// Rewraps a single downloaded file into the library, without touching the
    /// bitstream. Used for progressive and audio-only downloads.
    static func move(_ source: URL, to destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: source, to: destination)
    }

    private static func export(_ asset: AVAsset, to outputURL: URL) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw MergeError.exportUnavailable
        }
        session.outputURL = outputURL
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously {
                continuation.resume()
            }
        }

        switch session.status {
        case .completed:
            return
        case .cancelled:
            throw MergeError.exportFailed("The merge was cancelled.")
        default:
            throw MergeError.exportFailed(
                session.error?.localizedDescription ?? "The merge did not finish."
            )
        }
    }
}
