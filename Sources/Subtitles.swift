import Foundation

struct SubtitleCue: Equatable {
    let start: Double
    let end: Double
    let text: String
}

enum SubtitleParser {
    static func parse(url: URL) -> [SubtitleCue] {
        var data: Data?
        let access = url.startAccessingSecurityScopedResource()
        data = try? Data(contentsOf: url)
        if access { url.stopAccessingSecurityScopedResource() }
        guard let d = data else { return [] }
        let text = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? ""
        switch url.pathExtension.lowercased() {
        case "ass", "ssa": return parseASS(text)
        default: return parseSRT(text)
        }
    }

    static func timestamp(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = t.split(separator: ":").map(String.init)
        guard parts.count >= 2 else { return nil }
        var total = 0.0
        for p in parts { guard let v = Double(p) else { return nil }; total = total * 60 + v }
        return total
    }

    /// SRT and WebVTT
    static func parseSRT(_ text: String) -> [SubtitleCue] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var cues: [SubtitleCue] = []
        for block in normalized.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let comps = lines[ti].components(separatedBy: "-->")
            guard comps.count == 2,
                  let a = timestamp(comps[0]),
                  let b = timestamp(comps[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? "") else { continue }
            let body = lines[(ti + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let clean = body.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            if !clean.isEmpty { cues.append(SubtitleCue(start: a, end: b, text: clean)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    static func parseASS(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        var format: [String] = ["Layer","Start","End","Style","Name","MarginL","MarginR","MarginV","Effect","Text"]
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Format:") && format.count > 0 && line.contains("Start") {
                format = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            } else if line.hasPrefix("Dialogue:") {
                let body = String(line.dropFirst(9))
                let fields = body.split(separator: ",", maxSplits: max(format.count - 1, 1), omittingEmptySubsequences: false).map(String.init)
                guard let si = format.firstIndex(of: "Start"), let ei = format.firstIndex(of: "End"), let ti = format.firstIndex(of: "Text"),
                      fields.count > max(si, ei, ti), let a = timestamp(fields[si]), let b = timestamp(fields[ei]) else { continue }
                let t = fields[ti...].joined(separator: ",")
                    .replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
                    .trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { cues.append(SubtitleCue(start: a, end: b, text: t)) }
            }
        }
        return cues.sorted { $0.start < $1.start }
    }

    static func cue(at time: Double, in cues: [SubtitleCue]) -> String? {
        // binary search for last cue starting <= time
        var lo = 0, hi = cues.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= time { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard found >= 0 else { return nil }
        var texts: [String] = []
        var i = found
        while i >= 0 && i >= found - 5 {
            if cues[i].start <= time && time <= cues[i].end { texts.insert(cues[i].text, at: 0) }
            i -= 1
        }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }
}
