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
    static func mux(video videoURL: URL, audio audioURL: URL, into outputURL: URL) async throws {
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
        let duration = min(videoRange.duration, audioRange.duration)

        guard duration.isValid, duration.seconds > 0 else {
            throw MergeError.exportFailed("The downloaded files had no overlapping playable range.")
        }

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
