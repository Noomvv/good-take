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

    /// Не обрежет ли Resolve кусок у конца файла: обрезанный оставляет на своём месте чёрный кадр.
    /// Resolve считает в кадрах таймлайна и отдельно отбрасывает доли кадра у таймкода файла и у его длины.
    /// Измерено в Resolve 21 на 4762 кусках. ratio: сколько кадров клипа в кадре таймлайна, origin: таймкод файла в кадрах таймлайна.
    static func fits(_ first: Int64, _ length: Int64, of frames: Int64, ratio: Double, origin: Double) -> Bool {
        func whole(_ x: Double) -> Double { (x + 1e-6).rounded(.down) }
        return origin - whole(origin) + Double(first) / ratio + Double(length) <= whole(Double(frames) / ratio) + 1e-6
    }

    /// Начало в кадрах клипа и длина в кадрах таймлайна для отмеченных кадров first..<last.
    /// Начало всегда на целом кадре клипа: доли кадра Resolve округляет по-своему.
    private static func place(_ first: Int64, _ last: Int64, of frames: Int64, ratio: Double, origin: Double) -> (first: Int64, length: Int64) {
        // Длину округляем вверх, чтобы отмеченное вошло целиком.
        func needed(_ start: Int64) -> Int64 { max(1, Int64((Double(last - start) / ratio - 0.001).rounded(.up))) }
        if fits(first, needed(first), of: frames, ratio: ratio, origin: origin) { return (first, needed(first)) }

        // У конца файла места не хватает: берём короче или начинаем чуть раньше, смотря где виден более поздний кадр.
        var best: (first: Int64, length: Int64, seen: Int64)?
        let step = Int64(ratio.rounded(.up))
        for start in stride(from: first, through: max(0, first - 3 * step - 1), by: -1) {
            // Лишнего спереди не больше кадра таймлайна, дальше ищем, только если иначе кусок не помещается совсем.
            if best != nil, first - start > step { break }
            var length = needed(start)
            while length > 0, !fits(start, length, of: frames, ratio: ratio, origin: origin) { length -= 1 }
            guard length > 0 else { continue }
            let seen = min(last - 1, start + Int64((Double(length - 1) * ratio + 0.001).rounded(.down)))
            if seen > best?.seen ?? -1 { best = (start, length, seen) }
            if seen == last - 1 { break }
        }
        return best.map { ($0.first, $0.length) } ?? (0, 1)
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
                let begin = min(max(0, Int64((start / frame.seconds).rounded())), item.frames - 1)
                let last = min(max(begin + 1, Int64((end / frame.seconds).rounded())), item.frames)
                let (first, length) = place(begin, last, of: item.frames, ratio: main.frame.seconds / frame.seconds, origin: origin.seconds / main.frame.seconds)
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
