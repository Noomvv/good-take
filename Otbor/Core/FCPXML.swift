import Foundation

/// Таймлайн для DaVinci Resolve. Ссылается на исходники, ничего не рендерит.
enum FCPXML {
    struct Result {
        var xml: String
        var segmentCount: Int
        /// Одобренное, что не вошло: фото, звук и видео без прочитанного формата, длительности или частоты кадров.
        var skipped: [String]
    }

    /// Какие частоты у видео, которые войдут в таймлайн.
    struct Rates: Equatable {
        /// Частота таймлайна, если её не выбирали: та, что встречается чаще.
        var usual: Rational
        /// Самая частая частота самих клипов. От `usual` отличается у замедленной съёмки.
        var source: Rational
        var isMixed: Bool
        var pieces: Int
    }

    private struct Size: Hashable { var width: Int, height: Int }
    private struct Format: Hashable {
        var size: Size
        var frame: Rational
    }
    private typealias Item = (clip: Clip, format: Format, frames: Int64)

    /// nil: в таймлайн нечего положить.
    static func rates(_ clips: [Clip]) -> Rates? {
        let items = usable(clips).items
        guard let source = common(items, \.format.frame) else { return nil }
        return Rates(usual: FrameRates.timelineFrame(for: source), source: source, isMixed: Set(items.map(\.format.frame)).count > 1,
                     pieces: items.reduce(0) { $0 + pieces($1) })
    }

    /// Сколько кусков клип займёт на таймлайне.
    private static func pieces(_ item: Item) -> Int { max(1, item.clip.segments.count) }

    /// Что чаще встречается на таймлайне. При равенстве то, что идёт раньше.
    private static func common<T: Hashable>(_ items: [Item], _ value: (Item) -> T) -> T? {
        var order: [T] = [], votes: [T: Int] = [:]
        for item in items {
            let key = value(item)
            if votes[key] == nil { order.append(key) }
            votes[key, default: 0] += pieces(item)
        }
        return order.max { votes[$0]! < votes[$1]! }
    }

    private static func usable(_ clips: [Clip]) -> (items: [Item], skipped: [String]) {
        let approved = clips.filter { $0.status == .approved && !$0.isMissing }
        var skipped: [String] = []
        var items: [Item] = []
        for clip in approved {
            guard clip.kind == .video, let w = clip.width, let h = clip.height, let frame = clip.frameDuration, let d = clip.duration,
                  case let frames = Int64((d / frame.seconds + 0.01).rounded(.down)), frames > 0
            else { skipped.append(clip.path); continue }
            items.append((clip, Format(size: Size(width: w, height: h), frame: frame), frames))
        }
        return (items, skipped)
    }

    /// frame: частота таймлайна, nil: взять у клипов.
    static func make(_ clips: [Clip], root: URL, name: String, frame: Rational? = nil) -> Result {
        let (usable, skipped) = usable(clips)
        guard let size = common(usable, \.format.size), let usual = common(usable, \.format.frame) else {
            return Result(xml: "", segmentCount: 0, skipped: skipped)
        }

        let main = Format(size: size, frame: frame ?? FrameRates.timelineFrame(for: usual))
        var order: [Format] = []
        for format in usable.map(\.format) + [main] where !order.contains(format) { order.append(format) }
        let formatID = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, "r\($0 + 1)") })

        var resources = "", spine = ""
        for format in order {
            resources += "        <format id=\"\(formatID[format]!)\" frameDuration=\"\(time(format.frame))\" width=\"\(format.size.width)\" height=\"\(format.size.height)\"/>\n"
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
                var first = min(max(0, Int64((start / frame.seconds).rounded())), item.frames - 1)
                let last = min(max(first + 1, Int64((end / frame.seconds).rounded())), item.frames)
                // Длительность на таймлайне должна попадать в его сетку кадров, а не в сетку клипа.
                // Округляем вверх, чтобы отмеченное вошло целиком.
                let ratio = main.frame.seconds / frame.seconds
                var length = max(1, Int64((Double(last - first) / ratio - 0.001).rounded(.up)))
                let room = Double(item.frames - first)
                if Double(length) * ratio > room + 1e-6 {
                    // Файл кончается раньше. Кусок, который хоть немного выходит за конец, Resolve обрезает на кадр и оставляет на его месте чёрный.
                    let fitting = Int64((room / ratio + 1e-6).rounded(.down))
                    if Double(fitting - 1) * ratio >= Double(last - first - 1) - 0.001 {
                        // И без последнего кадра таймлайна виден каждый отмеченный кадр.
                        length = fitting
                    } else {
                        // Начинаем раньше, но с целого кадра клипа: доли кадра Resolve округляет по-своему, и конец снова не помещается.
                        first = max(0, item.frames - Int64((Double(length) * ratio - 1e-6).rounded(.up)))
                        // И занимаем всё место до конца файла: иначе последний отмеченный кадр может не попасть на таймлайн.
                        length = max(1, Int64((Double(item.frames - first) / ratio + 1e-6).rounded(.down)))
                    }
                }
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
