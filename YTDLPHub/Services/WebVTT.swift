import Foundation

/// One subtitle line and the window it belongs to.
struct SubtitleCue: Equatable {
    var start: Double
    var end: Double
    var text: String

    func covers(_ time: Double) -> Bool { time >= start && time < end }
}

/// A minimal WebVTT reader, enough for the captions YouTube serves.
///
/// AVFoundation will not show a sidecar .vtt against a local file -- external
/// subtitle tracks only come in through HLS or a media selection baked into
/// the asset -- so the cues are parsed here and drawn over the player instead.
/// That also means the look is ours, which is what allows a readable size over
/// video on a phone.
enum WebVTT {
    static func parse(_ text: String) -> [SubtitleCue] {
        // Normalise line endings first: files arrive with any of the three.
        let normalised = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var cues: [SubtitleCue] = []

        for block in normalised.components(separatedBy: "\n\n") {
            let lines = block
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }
            // NOTE blocks and the WEBVTT header carry no cues.
            guard !lines[0].hasPrefix("NOTE"), !lines[0].hasPrefix("WEBVTT") else { continue }

            // A cue may be preceded by an identifier line, so find the timing
            // line rather than assuming it comes first.
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }),
                  let (start, end) = parseTiming(lines[timingIndex]) else { continue }

            let body = lines[(timingIndex + 1)...]
                .map(stripTags)
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            guard !body.isEmpty, end > start else { continue }

            cues.append(SubtitleCue(start: start, end: end, text: body))
        }

        // Auto-generated captions repeat each line as a rolling preview, so
        // the same text arrives twice with touching windows. Collapsing them
        // stops the overlay flickering through duplicates.
        return deduplicate(cues.sorted { $0.start < $1.start })
    }

    static func load(_ url: URL) -> [SubtitleCue] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text)
    }

    /// "00:00:01.000 --> 00:00:04.000 align:start position:0%"
    private static func parseTiming(_ line: String) -> (Double, Double)? {
        let halves = line.components(separatedBy: "-->")
        guard halves.count == 2 else { return nil }
        // Trailing cue settings sit after the end stamp, space separated.
        let endField = halves[1].trimmingCharacters(in: .whitespaces)
            .components(separatedBy: " ")[0]
        guard let start = seconds(halves[0].trimmingCharacters(in: .whitespaces)),
              let end = seconds(endField) else { return nil }
        return (start, end)
    }

    /// Accepts both HH:MM:SS.mmm and MM:SS.mmm.
    private static func seconds(_ stamp: String) -> Double? {
        let parts = stamp.components(separatedBy: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var total: Double = 0
        for part in parts {
            guard let value = Double(part.replacingOccurrences(of: ",", with: ".")) else { return nil }
            total = total * 60 + value
        }
        return total
    }

    /// Removes `<c>`, `<00:00:01.000>` and friends, which YouTube's automatic
    /// captions are full of, and decodes the handful of entities that appear.
    private static func stripTags(_ line: String) -> String {
        var output = ""
        var insideTag = false
        for character in line {
            if character == "<" { insideTag = true; continue }
            if character == ">" { insideTag = false; continue }
            if !insideTag { output.append(character) }
        }
        return output
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func deduplicate(_ cues: [SubtitleCue]) -> [SubtitleCue] {
        var result: [SubtitleCue] = []
        for cue in cues {
            if var last = result.last, last.text == cue.text, cue.start <= last.end + 0.2 {
                // Same words, continuing window: extend rather than repeat.
                last.end = max(last.end, cue.end)
                result[result.count - 1] = last
            } else {
                result.append(cue)
            }
        }
        return result
    }
}
