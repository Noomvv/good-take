import Foundation

/// Таймлайн для DaVinci Resolve. Ссылается на исходники, ничего не рендерит.
enum FCPXML {
    struct Result {
        var xml: String
        var segmentCount: Int
        /// Одобренное, что не вошло: фото, звук и видео без прочитанного формата, длительности или частоты кадров.
        var skipped: [String]
    }

    private struct Format: Hashable {
        var width: Int, height: Int
        var frame: Rational
    }

    static func make(_ clips: [Clip], root: URL, name: String) -> Result {
        let approved = clips.filter { $0.status == .approved && !$0.isMissing }
        var skipped: [String] = []
        var usable: [(clip: Clip, format: Format, frames: Int64)] = []
        for clip in approved {
            guard clip.kind == .video, let w = clip.width, let h = clip.height, let frame = clip.frameDuration, let d = clip.duration,
                  case let frames = Int64((d / frame.seconds + 0.01).rounded(.down)), frames > 0
            else { skipped.append(clip.path); continue }
            usable.append((clip, Format(width: w, height: h, frame: frame), frames))
        }
        guard !usable.isEmpty else { return Result(xml: "", segmentCount: 0, skipped: skipped) }

        // Настройки таймлайна берём у большинства клипов.
        var order: [Format] = []
        var votes: [Format: Int] = [:]
        for item in usable {
            if votes[item.format] == nil { order.append(item.format) }
            votes[item.format, default: 0] += max(1, item.clip.segments.count)
        }
        let main = order.max { votes[$0]! < votes[$1]! }!
        let formatID = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, "r\($0 + 1)") })

        var resources = "", spine = ""
        for format in order {
            resources += "        <format id=\"\(formatID[format]!)\" frameDuration=\"\(time(format.frame))\" width=\"\(format.width)\" height=\"\(format.height)\"/>\n"
        }

        var position: Int64 = 0
        var count = 0
        for (i, item) in usable.enumerated() {
            let clip = item.clip, frame = item.format.frame
            let assetID = "a\(i + 1)"
            let origin = clip.sourceStart ?? Rational(0)
            let title = escape((clip.name as NSString).deletingPathExtension)
            let audio = clip.hasAudio == true ? " hasAudio=\"1\" audioSources=\"1\" audioChannels=\"2\"" : ""
            let src = escape(root.appending(path: clip.path, directoryHint: .notDirectory).absoluteString)
            resources += """
                    <asset id="\(assetID)" name="\(title)" start="\(time(origin))" duration="\(time(frame * item.frames))" hasVideo="1" format="\(formatID[item.format]!)" videoSources="1"\(audio)>
                        <media-rep kind="original-media" src="\(src)"/>
                    </asset>

            """
            let ranges: [(Double, Double, String)] = clip.segments.isEmpty
                ? [(0, Double(item.frames) * frame.seconds, clip.note)]
                : clip.segments.map { ($0.start, $0.end, $0.note.isEmpty ? clip.note : $0.note) }
            for (start, end, note) in ranges {
                let first = min(max(0, Int64((start / frame.seconds).rounded())), item.frames - 1)
                let last = min(max(first + 1, Int64((end / frame.seconds).rounded())), item.frames)
                // Длительность на таймлайне должна попадать в его сетку кадров, а не в сетку клипа.
                let length = max(1, Int64((Double(last - first) * frame.seconds / main.frame.seconds + 0.001).rounded(.down)))
                let attributes = "ref=\"\(assetID)\" name=\"\(title)\" offset=\"\(time(main.frame * position))\" start=\"\(time(origin + frame * first))\" duration=\"\(time(main.frame * length))\" tcFormat=\"NDF\""
                spine += note.isEmpty
                    ? "                        <asset-clip \(attributes)/>\n"
                    : "                        <asset-clip \(attributes)>\n                            <note>\(escape(note))</note>\n                        </asset-clip>\n"
                position += length
                count += 1
            }
        }

        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>
        <fcpxml version="1.9">
            <resources>
        \(resources)    </resources>
            <library>
                <event name="Good Take">
                    <project name="\(escape(name))">
                        <sequence format="\(formatID[main]!)" duration="\(time(main.frame * position))" tcStart="0s" tcFormat="NDF" audioLayout="stereo" audioRate="48k">
                            <spine>
        \(spine)                    </spine>
                        </sequence>
                    </project>
                </event>
            </library>
        </fcpxml>

        """
        return Result(xml: xml, segmentCount: count, skipped: skipped)
    }

    private static func time(_ r: Rational) -> String {
        r.den == 1 ? "\(r.num)s" : "\(r.num)/\(r.den)s"
    }

    static func escape(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 0x20 || $0 == "\n" || $0 == "\t" }))
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
