import AVFoundation
import Foundation

/// Describes what AVFoundation actually sees in a downloaded file.
///
/// Exists because of the doubled-duration bug: the video is 2.5 hours, the
/// file claims 5, and working out why needs the file's own timing data. The
/// file itself is gigabytes and cannot reasonably be sent anywhere, but this
/// is a few lines of text that can be pasted into a message.
///
/// Everything here is read from the file and the app's own records. No part
/// of the video's content is included.
enum MediaDiagnostics {
    static func report(for item: LibraryItem) async -> String {
        var lines: [String] = []
        lines.append("YTDLP Hub — file diagnostics")
        lines.append("")
        lines.append("Quality:   \(item.qualityLabel ?? "unknown")")
        lines.append("Audio only: \(item.isAudioOnly)")
        lines.append("File size: \(Formatters.bytes(item.fileSize) ?? "unknown")")

        if let expected = item.duration {
            lines.append("Expected:  \(Formatters.duration(seconds: expected))  (\(round(expected))s, from the extractor)")
        } else {
            lines.append("Expected:  not recorded")
        }
        if let note = item.note {
            lines.append("Note:      \(note)")
        }

        guard item.exists else {
            lines.append("")
            lines.append("The file is no longer on the device.")
            return lines.joined(separator: "\n")
        }

        let asset = AVURLAsset(url: item.fileURL)

        if let duration = try? await asset.load(.duration) {
            lines.append("Container: \(Formatters.duration(seconds: duration.seconds))  (\(round(duration.seconds))s, value \(duration.value) / timescale \(duration.timescale))")
        } else {
            lines.append("Container: unreadable")
        }

        let tracks = (try? await asset.load(.tracks)) ?? []
        lines.append("Tracks:    \(tracks.count)")

        for (index, track) in tracks.enumerated() {
            lines.append("")
            lines.append("  Track \(index + 1): \(track.mediaType.rawValue)")
            if let range = try? await track.load(.timeRange) {
                lines.append("    range     start \(round(range.start.seconds))s, duration \(round(range.duration.seconds))s")
                lines.append("              (\(range.duration.value) / \(range.duration.timescale))")
            }
            if let scale = try? await track.load(.naturalTimeScale) {
                lines.append("    timescale \(scale)")
            }
            if let rate = try? await track.load(.nominalFrameRate), rate > 0 {
                lines.append("    fps       \(String(format: "%.3f", rate))")
            }
            if let bitrate = try? await track.load(.estimatedDataRate), bitrate > 0 {
                lines.append("    bitrate   \(Int(bitrate / 1000)) kbps")
            }
            if let descriptions = try? await track.load(.formatDescriptions) {
                let codecs = descriptions.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) }
                lines.append("    codec     \(codecs.joined(separator: ", "))")
            }
            // A track whose segments do not add up to its stated range is the
            // shape a doubled duration would take.
            if let segments = try? await track.load(.segments) {
                let total = segments.reduce(0.0) { $0 + $1.timeMapping.target.duration.seconds }
                lines.append("    segments  \(segments.count), totalling \(round(total))s")
            }
        }

        return lines.joined(separator: "\n")
    }

    private static func round(_ value: Double) -> String {
        value.isFinite ? String(format: "%.1f", value) : "not a number"
    }

    /// Renders a CoreMedia four-character code, e.g. 'avc1'.
    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]
        let text = String(bytes: bytes, encoding: .ascii) ?? ""
        return text.trimmingCharacters(in: .whitespaces).isEmpty ? "\(code)" : text
    }
}
