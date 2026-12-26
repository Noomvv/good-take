import Foundation
import Testing
@testable import Otbor

/// Временная папка-архив, убирается после теста.
final class TempArchive {
    let archive: Archive
    init(_ files: [String: String]) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "otbor-\(UUID().uuidString)", directoryHint: .isDirectory)
        archive = Archive(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (path, content) in files { try write(path, content) }
    }
    deinit { try? FileManager.default.removeItem(at: archive.root) }

    func write(_ path: String, _ content: String) throws {
        let url = archive.url(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }
    func read(_ path: String) -> String? { try? String(contentsOf: archive.url(path), encoding: .utf8) }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: archive.url(path).path) }
}

struct ArchiveTests {
    @Test func scanFindsMediaAndSkipsService() throws {
        let t = try TempArchive([
            "a.MP4": "1", "день 1/b.mkv": "2", "день 1/c.HEIC": "3", "notes.txt": "x", "s.wav": "4",
            "_Отбор/кадры/x/00.jpg": "5", "Одобрено/d.mov": "6", ".hidden.mov": "7", "code.ts": "8",
        ])
        let files = try t.archive.scan()
        #expect(Set(files.map(\.path)) == ["a.MP4", "день 1/b.mkv", "день 1/c.HEIC", "s.wav", "Одобрено/d.mov"])
        let clips = Archive.reconcile([], with: files)
        #expect(clips.first { $0.path == "Одобрено/d.mov" }?.status == .approved)
        #expect(clips.first { $0.path == "Одобрено/d.mov" }?.originalPath == "d.mov")
    }

    @Test func moveKeepsSubfoldersAndCarriesSidecars() throws {
        let t = try TempArchive(["д1/C1.MP4": "v", "д1/C1M01.XML": "m", "д1/C1.SRT": "s", "д1/C10.SRT": "чужой"])
        let to = try t.archive.move("д1/C1.MP4", to: "Одобрено/д1/C1.MP4").path
        #expect(to == "Одобрено/д1/C1.MP4")
        #expect(t.read("Одобрено/д1/C1.MP4") == "v")
        #expect(t.exists("Одобрено/д1/C1M01.XML") && t.exists("Одобрено/д1/C1.SRT"))
        #expect(t.exists("д1/C10.SRT") && !t.exists("д1/C1.MP4"))

        #expect(try t.archive.move(to, to: "д1/C1.MP4").path == "д1/C1.MP4")
        #expect(t.exists("д1/C1.SRT") && t.exists("д1/C1M01.XML"))
        #expect(!t.exists("Одобрено/д1"))
    }

    @Test func moveNeverOverwrites() throws {
        let t = try TempArchive(["a.mov": "новый", "Удалить/a.mov": "старый"])
        #expect(try t.archive.move("a.mov", to: "Удалить/a.mov").path == "Удалить/a (2).mov")
        #expect(t.read("Удалить/a.mov") == "старый")
        #expect(t.read("Удалить/a (2).mov") == "новый")
    }

    @Test func sharedSidecarStaysUntilLastOwner() throws {
        let t = try TempArchive(["i.CR3": "r", "i.JPG": "j", "i.xmp": "x"])
        _ = try t.archive.move("i.CR3", to: "Одобрено/i.CR3")
        #expect(t.exists("i.xmp"))
        _ = try t.archive.move("i.JPG", to: "Одобрено/i.JPG", twins: ["Одобрено/i.CR3"])
        #expect(t.exists("Одобрено/i.xmp"))
    }

    @Test func ownSidecarNeverStaysBehind() throws {
        let t = try TempArchive(["C1.MP4": "v", "C1.JPG": "j", "C1.MP4.xmp": "свой", "C1.xmp": "общий"])
        _ = try t.archive.move("C1.MP4", to: "Удалить/C1.MP4", keeper: "C1.JPG")
        #expect(t.exists("Удалить/C1.MP4.xmp") && t.exists("C1.xmp"))
    }

    @Test func strangersNeverShareName() throws {
        let t = try TempArchive(["Одобрено/X/D1.JPG": "чужой", "Б/D1.MP4": "v", "Б/D1.DNG": "r", "Б/D1.SRT": "s"])
        let video = try t.archive.move("Б/D1.MP4", to: "Одобрено/X/D1.MP4", twins: ["Б/D1.DNG"])
        #expect(video.path == "Одобрено/X/D1 (2).MP4" && video.extras.isEmpty)
        let raw = try t.archive.move("Б/D1.DNG", to: "Одобрено/X/D1.DNG", twins: [video.path])
        #expect(raw.path == "Одобрено/X/D1 (2).DNG" && t.exists("Одобрено/X/D1 (2).SRT"))
        #expect(raw.extras == [.init(from: "Б/D1.SRT", to: "Одобрено/X/D1 (2).SRT")])
    }

    @Test func movingMissingFileThrows() throws {
        let t = try TempArchive([:])
        #expect(throws: ArchiveError.self) { try t.archive.move("нет.mov", to: "Одобрено/нет.mov") }
    }

    @Test func reconcileFindsMovedAndMarksMissing() {
        var crashed = Clip(path: "д/a.mov", originalPath: "д/a.mov", kind: .video, fileSize: 10)
        crashed.segments = [Segment(start: 1, end: 2)]
        let renamed = Clip(path: "b.mov", originalPath: "b.mov", kind: .video, fileSize: 20)
        let gone = Clip(path: "Удалить/c.mov", originalPath: "c.mov", kind: .video, status: .rejected, fileSize: 30)
        let result = Archive.reconcile([crashed, renamed, gone], with: [
            ScannedFile(path: "Одобрено/д/a.mov", size: 10, kind: .video),
            ScannedFile(path: "другая/b.mov", size: 20, kind: .video),
            ScannedFile(path: "новый.mov", size: 5, kind: .video),
        ])
        let a = result.first { $0.id == crashed.id }!, b = result.first { $0.id == renamed.id }!, c = result.first { $0.id == gone.id }!
        #expect(a.status == .approved && a.path == "Одобрено/д/a.mov" && a.originalPath == "д/a.mov" && a.segments.count == 1)
        #expect(b.path == "другая/b.mov" && b.originalPath == "другая/b.mov" && b.status == .new)
        #expect(c.isMissing)
        #expect(result.count == 4)
    }

    @Test func manifestSurvivesRoundTripAndBrokenFileIsKept() throws {
        let t = try TempArchive([:])
        var clip = Clip(path: "Одобрено/a.mov", originalPath: "a.mov", kind: .video, status: .approved)
        clip.duration = 12
        clip.frameDuration = Rational(1001, 30000)
        clip.segments = [Segment(start: 1.5, end: 4, note: "дрон\nнад морем", frames: ["_Отбор/кадры/a/1.jpg"])]
        try t.archive.save([clip])
        #expect(try t.archive.load().clips == [clip])
        let text = try #require(t.read("_Отбор/МАНИФЕСТ.md"))
        #expect(text.contains("## Одобрено/a.mov") && text.contains("1.5 – 4 с") && text.contains("дрон над морем"))

        try t.write("_Отбор/manifest.json", "{ сломано")
        #expect(throws: ArchiveError.self) { try t.archive.load() }
        #expect(t.read("_Отбор/manifest.json") == "{ сломано")
    }

    @Test func markdownHidesNotApproved() {
        let clips = [Clip(path: "секрет.mov", originalPath: "секрет.mov", kind: .video),
                     Clip(path: "Удалить/плохой.mov", originalPath: "плохой.mov", kind: .video, status: .rejected)]
        let text = ManifestMarkdown.render(clips)
        #expect(!text.contains("секрет.mov") && !text.contains("плохой.mov") && text.contains("Не просмотрено: 1. Брак: 1."))
    }
}

struct TimeTests {
    @Test func timecodeAndRates() {
        #expect(Timecode.string(3661.2, frameSeconds: 0.04) == "01:01:01:05")
        #expect(FrameRates.frameDuration(fps: 29.98) == Rational(1001, 30000))
        #expect(FrameRates.frameDuration(fps: 23.976) == Rational(1001, 24000))
        #expect(FrameRates.frameDuration(fps: 25) == Rational(1, 25))
        #expect(FrameRates.frameDuration(fps: 15) == Rational(1, 15))
        #expect(Rational(1, 25) + Rational(1001, 30000) == Rational(2201, 30000))
        #expect(FrameExtractor.fileName(3661.25) == "01-01-01.250.jpg")
        #expect(FrameExtractor.times(start: 0, end: 60).count == 6)
    }

    @Test func visibleFrame() {
        func at(_ t: Double, _ frame: Double = 0.04, _ d: Double = 4) -> Double { Timecode.visibleFrame(t, frameSeconds: frame, duration: d) }
        #expect(abs(at(1.03) - 1) < 1e-9 && abs(at(1.04) - 1.04) < 1e-9 && abs(at(4) - 3.96) < 1e-9 && at(-1) == 0)
        #expect(Timecode.string(1.03, frameSeconds: 0.04) == "00:00:01:00")
        // Начало каждого кадра остаётся своим кадром на всех частотах.
        for frame in [1001.0 / 24000, 1001.0 / 30000, 1001.0 / 60000, 1.0 / 240] {
            #expect((0..<5000).allSatisfy { Timecode.frame(at: Double($0) * frame, frameSeconds: frame) == $0 })
        }
    }

    @Test func fcpxml() throws {
        func video(_ path: String, _ frame: Rational, _ status: Status = .approved) -> Clip {
            var c = Clip(path: path, originalPath: path, kind: .video, status: status)
            c.width = 1920; c.height = 1080; c.duration = 10; c.frameDuration = frame; c.hasAudio = true; c.playable = true
            return c
        }
        var a = video("Одобрено/R&D \"1\".mov", Rational(1, 25))
        a.sourceStart = Rational(3600)
        a.segments = [Segment(start: 1, end: 3, note: "a < b"), Segment(start: 5, end: 6)]
        let b = video("Одобрено/b.mov", Rational(1001, 30000))
        var broken = video("Одобрено/x.mkv", Rational(1, 25)); broken.duration = nil
        let result = FCPXML.make([a, b, broken, video("нет.mov", Rational(1, 25), .new),
                                   Clip(path: "Одобрено/z.wav", originalPath: "z.wav", kind: .audio, status: .approved),
                                   Clip(path: "Одобрено/z.jpg", originalPath: "z.jpg", kind: .photo, status: .approved)], root: URL(filePath: "/Volumes/Мой диск"), name: "T")
        #expect(result.segmentCount == 3)
        #expect(result.skipped == ["Одобрено/x.mkv", "Одобрено/z.wav", "Одобрено/z.jpg"])
        let doc = try XMLDocument(xmlString: result.xml)
        let clips = try doc.nodes(forXPath: "//spine/asset-clip").compactMap { $0 as? XMLElement }
        func at(_ i: Int, _ n: String) -> String? { clips[i].attribute(forName: n)?.stringValue }
        #expect(at(0, "start") == "3601s" && at(0, "duration") == "2s" && at(0, "offset") == "0s")
        #expect(at(1, "start") == "3605s" && at(1, "offset") == "2s")
        #expect(at(2, "offset") == "3s")
        // Длительность клипа 29.97 приведена к сетке таймлайна 25 к/с.
        #expect(at(2, "duration") == "249/25s")
        let src = try doc.nodes(forXPath: "//media-rep/@src").first?.stringValue
        #expect(URL(string: src ?? "")?.path == "/Volumes/Мой диск/Одобрено/R&D \"1\".mov")
    }
}

struct TimelineTests {
    private let f23 = Rational(1001, 24000), f25 = Rational(1, 25), f29 = Rational(1001, 30000), f59 = Rational(1001, 60000)

    private func video(_ frame: Rational, _ segments: [(Double, Double)] = [], frames: Int64 = 600, size: (Int, Int) = (1920, 1080)) -> Clip {
        var c = Clip(path: "Одобрено/\(UUID()).mov", originalPath: "a.mov", kind: .video, status: .approved)
        c.width = size.0; c.height = size.1; c.duration = Double(frames) * frame.seconds; c.frameDuration = frame; c.playable = true
        c.segments = segments.map { Segment(start: $0.0, end: $0.1) }
        return c
    }

    private func seconds(_ text: String?) -> Double {
        let parts = (text ?? "").dropLast().split(separator: "/").compactMap { Double($0) }
        return parts.count == 2 ? parts[0] / parts[1] : parts.first ?? -1
    }

    @Test func usualRateIsTheMostCommon() throws {
        let rates = try #require(FCPXML.rates([video(f25, size: (3840, 2160)), video(f29), video(f29, size: (1080, 1920))]))
        #expect(rates == FCPXML.Rates(usual: f29, source: f29, isMixed: true, pieces: 3))
        // Считаем куски на таймлайне, а не файлы.
        #expect(FCPXML.rates([video(f29), video(f29), video(f25, [(0, 1), (2, 3), (4, 5)])])?.usual == f25)
        #expect(FCPXML.rates([video(f59)]) == FCPXML.Rates(usual: f59, source: f59, isMixed: false, pieces: 1))
        #expect(FCPXML.rates([Clip(path: "Одобрено/a.wav", originalPath: "a.wav", kind: .audio, status: .approved)]) == nil)
    }

    @Test func slowMotionGetsRateResolveOpens() {
        #expect(FrameRates.timelineFrame(for: Rational(1, 240)) == Rational(1, 60))
        #expect(FrameRates.timelineFrame(for: Rational(1, 200)) == Rational(1, 50))
        #expect(FrameRates.timelineFrame(for: Rational(1001, 240000)) == f59)
        #expect(FrameRates.timelineFrame(for: Rational(1, 15)) == Rational(1, 30))
        #expect(FrameRates.timelineFrame(for: Rational(1, 120)) == Rational(1, 120))
        #expect(FrameRates.timeline.map(FrameRates.title) == ["23,976", "24", "25", "29,97", "30", "50", "59,94", "60"])
    }

    @Test func chosenRateBecomesSequenceFormat() throws {
        for frame in FrameRates.timeline {
            let xml = FCPXML.make([video(f25, [(1, 3)]), video(f25)], root: URL(filePath: "/a"), name: "T", frame: frame).xml
            let doc = try XMLDocument(xmlString: xml)
            let id = try #require(try doc.nodes(forXPath: "//sequence/@format").first?.stringValue)
            let format = try #require(try doc.nodes(forXPath: "//format[@id='\(id)']").first as? XMLElement)
            #expect(abs(seconds(format.attribute(forName: "frameDuration")?.stringValue) - frame.seconds) < 1e-9)
            #expect(format.attribute(forName: "width")?.stringValue == "1920")
            // Клип по-прежнему описан своей частотой.
            #expect(try doc.nodes(forXPath: "//asset").allSatisfy { ($0 as? XMLElement)?.attribute(forName: "format")?.stringValue == "r1" })
        }
    }

    /// Отмеченное входит целиком, лишнего меньше кадра, за край файла не выходим, куски идут без дыр.
    @Test func markedPieceFitsOnAnyTimeline() throws {
        for source in [f23, f25, f29, f59, Rational(1, 60), Rational(1, 240)] {
            let last = 600 * source.seconds
            let marks = [(89.0, 270.0), (0, 1), (1, 2), (7, 311), (599, 600), (400, 600), (593, 598)].map { ($0.0 * source.seconds, $0.1 * source.seconds) }
            for frame in FrameRates.timeline {
                let xml = FCPXML.make([video(source, marks)], root: URL(filePath: "/a"), name: "T", frame: frame).xml
                let pieces = try XMLDocument(xmlString: xml).nodes(forXPath: "//spine/asset-clip").compactMap { $0 as? XMLElement }
                #expect(pieces.count == marks.count)
                var position = 0.0
                for (piece, mark) in zip(pieces, marks) {
                    let start = seconds(piece.attribute(forName: "start")?.stringValue), length = seconds(piece.attribute(forName: "duration")?.stringValue)
                    // У самого конца файла Resolve режет куски, поэтому там начало может уйти чуть раньше, а конец не дойти до края.
                    let lost = mark.1 > last - 2 * frame.seconds ? frame.seconds + source.seconds : 0
                    #expect(start > mark.0 - 2 * frame.seconds - 3 * source.seconds - 1e-6 && start <= mark.0 + 1e-6 && start + length >= mark.1 - lost - 1e-6, "\(source) \(frame) \(mark)")
                    #expect(length < mark.1 - mark.0 + frame.seconds + lost + 1e-6 && start >= 0 && start + length <= last + 1e-6, "\(source) \(frame) \(mark)")
                    #expect(abs(start / source.seconds - (start / source.seconds).rounded()) < 1e-6, "\(source) \(frame) \(mark)")
                    #expect(abs(length / frame.seconds - (length / frame.seconds).rounded()) < 1e-6)
                    #expect(abs(seconds(piece.attribute(forName: "offset")?.stringValue) - position) < 1e-6)
                    position += length
                }
            }
        }
        // Последний кадр клипа 25 к/с на таймлайне 60: он сам, без предыдущего.
        let tail = FCPXML.make([video(f25, [(599 * 0.04, 24)])], root: URL(filePath: "/a"), name: "T", frame: Rational(1, 60)).xml
        #expect(tail.contains("start=\"599/25s\" duration=\"1/30s\""))
        // 29,97 до конца файла и один последний кадр на таймлайне 25: оба кончаются на предпоследнем кадре, последний Resolve не покажет.
        let ends = FCPXML.make([video(f29, [(569 * f29.seconds, 600 * f29.seconds), (599 * f29.seconds, 600 * f29.seconds)])], root: URL(filePath: "/a"), name: "T", frame: f25).xml
        #expect(ends.contains("start=\"189189/10000s\" duration=\"27/25s\"") && ends.contains("start=\"299299/15000s\" duration=\"1/25s\""))
        // Клип целиком остаётся в пределах файла.
        for frame in FrameRates.timeline {
            let xml = FCPXML.make([video(f29)], root: URL(filePath: "/a"), name: "T", frame: frame).xml
            let piece = try #require(try XMLDocument(xmlString: xml).nodes(forXPath: "//spine/asset-clip").first as? XMLElement)
            let length = seconds(piece.attribute(forName: "duration")?.stringValue)
            #expect(seconds(piece.attribute(forName: "start")?.stringValue) == 0 && length <= 20.02 + 1e-6 && length > 20.02 - frame.seconds - f29.seconds)
        }
        // Тот самый кусок с проверки в Resolve: 182 кадра 29,97 на таймлайне 25.
        let xml = FCPXML.make([video(f29, [(89 * f29.seconds, 271 * f29.seconds)])], root: URL(filePath: "/a"), name: "T", frame: f25).xml
        #expect(xml.contains("duration=\"152/25s\" tcFormat"))
    }

    /// Замеры в Resolve 21: клип из 120 кадров, отрезок с каждого кадра до конца файла и на кадр таймлайна короче.
    /// Сколько из них Resolve обрезал, оставив чёрный кадр.
    private static let measured: [(clip: Rational, start: (Int64, Int64, Int64, Int64), timeline: Rational, cutLongest: Int, cutShorter: Int)] = {
        let f24 = Rational(1, 24), f25 = Rational(1, 25), f29 = Rational(1001, 30000), f50 = Rational(1, 50)
        return [
            (f25, (0, 0, 0, 0), f29, 96, 0), (f25, (0, 0, 0, 0), f24, 20, 0), (f25, (0, 0, 0, 0), f50, 0, 0),
            (f25, (0, 0, 0, 1), f29, 120, 0), (f25, (1, 0, 0, 0), f29, 114, 0), (f25, (10, 12, 33, 8), f29, 113, 0),
            (f25, (10, 12, 33, 8), f24, 105, 0), (f25, (10, 12, 33, 8), f50, 0, 0),
            (f25, (10, 12, 33, 9), f29, 120, 16), (f25, (23, 10, 5, 13), f29, 120, 93),
            (f29, (0, 0, 0, 0), f25, 19, 0), (f29, (0, 0, 0, 0), f24, 23, 0), (f29, (0, 0, 0, 0), f50, 39, 0),
            (f29, (0, 0, 0, 1), f25, 119, 0), (f29, (1, 0, 0, 0), f25, 19, 0), (f29, (10, 12, 33, 8), f25, 79, 0),
            (f29, (10, 12, 33, 8), f24, 72, 0), (f29, (10, 12, 33, 8), f50, 120, 39),
            (f29, (10, 12, 33, 9), f25, 59, 0), (f29, (23, 10, 5, 13), f25, 119, 13),
        ]
    }()

    private static func origin(_ t: (Int64, Int64, Int64, Int64), _ frame: Rational) -> Rational {
        frame * ((t.0 * 3600 + t.1 * 60 + t.2) * Int64((1 / frame.seconds).rounded()) + t.3)
    }

    @Test func ruleMatchesResolve() {
        for m in Self.measured {
            let ratio = m.timeline.seconds / m.clip.seconds, origin = Self.origin(m.start, m.clip).seconds / m.timeline.seconds
            var cut = [0, 0]
            for first in 0..<120 as Range<Int64> {
                let longest = Int64((Double(120 - first) / ratio + 1e-9).rounded(.down))
                for (i, length) in [longest, longest - 1].enumerated() where length > 0 && !FCPXML.fits(first, length, of: 120, ratio: ratio, origin: origin) { cut[i] += 1 }
            }
            // Пропустить обрезку нельзя. Быть строже Resolve на один кусок можно: чёрного кадра это не даёт.
            #expect((m.cutLongest...m.cutLongest + 1).contains(cut[0]) && (m.cutShorter...m.cutShorter + 1).contains(cut[1]), "\(m) \(cut)")
        }
    }

    /// Любой отрезок у конца клипа, с таймкодом и без, на любом таймлайне: Resolve его не обрежет, а последний видимый кадр рядом с концом.
    @Test func pieceAtTheEndIsNeverCut() throws {
        for source in [f23, f25, f29, f59, Rational(1, 60), Rational(1, 240)] {
            for start in [(0, 0, 0, 0), (0, 0, 0, 1), (10, 12, 33, 7), (23, 10, 5, 13)] as [(Int64, Int64, Int64, Int64)] {
                let origin = Self.origin(start, source)
                for frames in [119, 120, 121, 600] as [Int64] {
                    var clip = video(source, (1...40).map { (Double(frames - $0) * source.seconds, Double(frames) * source.seconds) }, frames: frames)
                    clip.sourceStart = origin
                    for frame in FrameRates.timeline {
                        let ratio = frame.seconds / source.seconds
                        let xml = FCPXML.make([clip], root: URL(filePath: "/a"), name: "T", frame: frame).xml
                        let pieces = try XMLDocument(xmlString: xml).nodes(forXPath: "//spine/asset-clip").compactMap { $0 as? XMLElement }
                        #expect(pieces.count == 40)
                        for (i, piece) in pieces.enumerated() {
                            let first = Int64(((seconds(piece.attribute(forName: "start")?.stringValue) - origin.seconds) / source.seconds).rounded())
                            let length = Int64((seconds(piece.attribute(forName: "duration")?.stringValue) / frame.seconds).rounded())
                            #expect(FCPXML.fits(first, length, of: frames, ratio: ratio, origin: origin.seconds / frame.seconds), "\(source) \(start) \(frame) \(frames) \(i + 1)")
                            #expect(Double(first) > Double(frames) - Double(i + 1) - 3 * ratio - 4, "\(source) \(start) \(frame) \(frames) \(i + 1)")
                            let seen = Double(first) + Double(length - 1) * ratio
                            #expect(seen > Double(frames - 1) - 3 * max(1, ratio) - 1, "\(source) \(start) \(frame) \(frames) \(i + 1): \(seen)")
                        }
                    }
                }
            }
        }
    }

    /// Случаи с проверки в Resolve: здесь были чёрные кадры или зря терялся последний.
    @Test func endsSeenInResolve() {
        func xml(_ clip: Clip, _ frame: Rational, _ start: Rational = Rational(0)) -> String {
            var clip = clip
            clip.sourceStart = start
            return FCPXML.make([clip], root: URL(filePath: "/a"), name: "T", frame: frame).xml
        }
        #expect(xml(video(f25, [(4.4, 4.8)], frames: 120), f29).contains("start=\"22/5s\" duration=\"11011/30000s\""))
        // Целый клип 29,97 на 25 занимает 100 кадров, а с таймкодом не на границе кадра 99.
        #expect(xml(video(f29, frames: 120), f25).contains("duration=\"4s\" tcFormat"))
        #expect(xml(video(f29, frames: 120), f25, Self.origin((10, 12, 33, 7), f29)).contains("duration=\"99/25s\" tcFormat"))
        // Целый клип 25 на 29,97: 143 кадра, с таймкодом 142.
        #expect(xml(video(f25, frames: 120), f29).contains("duration=\"143143/30000s\" tcFormat"))
        #expect(xml(video(f25, frames: 120), f29, Self.origin((10, 12, 33, 7), f25)).contains("duration=\"71071/15000s\" tcFormat"))
        // При одинаковой частоте таймкод ничего не отнимает.
        #expect(xml(video(f25, frames: 120), f25, Self.origin((10, 12, 33, 7), f25)).contains("duration=\"24/5s\" tcFormat"))
    }
}

struct FolderTests {
    @Test func destinationFolderIsNotSourceFolder() throws {
        let t = try TempArchive(["Одобрено/Закат/a.mov": "1", "Одобрено/день 1/b.mov": "22"])
        let clips = Archive.reconcile([], with: try t.archive.scan(), folders: ["Закат"])
        let a = try #require(clips.first { $0.name == "a.mov" }), b = try #require(clips.first { $0.name == "b.mov" })
        #expect(a.folder == "Закат" && a.originalPath == "a.mov" && a.status == .approved)
        #expect(b.folder == nil && b.originalPath == "день 1/b.mov")
    }

    @Test func movedInFinderKeepsOriginAndFindsFolder() {
        let clip = Clip(path: "Одобрено/д/a.mov", originalPath: "д/a.mov", kind: .video, status: .approved, fileSize: 10)
        var marked = Clip(path: "Одобрено/b.mov", originalPath: "b.mov", kind: .video, status: .approved, fileSize: 20)
        marked.segments = [Segment(start: 0, end: 1)]
        let result = Archive.reconcile([clip, marked], with: [
            ScannedFile(path: "Одобрено/Интро/a.mov", size: 10, kind: .video), ScannedFile(path: "b.mov", size: 20, kind: .video),
        ])
        let a = result.first { $0.id == clip.id }!, b = result.first { $0.id == marked.id }!
        #expect(a.folder == "Интро" && a.originalPath == "д/a.mov")
        #expect(b.status == .new && b.held == true)
    }

    @Test func crashAfterMoveIntoFolder() {
        let clip = Clip(path: "д/a.mov", originalPath: "д/a.mov", kind: .video, fileSize: 10)
        let twin = Clip(path: "е/a.mov", originalPath: "е/a.mov", kind: .video, fileSize: 10)
        let result = Archive.reconcile([clip, twin], with: [
            ScannedFile(path: "Одобрено/Закат/a.mov", size: 10, kind: .video), ScannedFile(path: "е/a.mov", size: 10, kind: .video),
        ], folders: ["Закат"])
        #expect(result.first { $0.id == clip.id }?.folder == "Закат" && result.count == 2)
    }

    @Test func names() throws {
        #expect(try Archive.folderName("  Закат ") == "Закат")
        for bad in ["", "  ", "a/b", "a:b", ".x", "..", "a\nb", String(repeating: "я", count: 101)] {
            #expect(throws: ArchiveError.self) { try Archive.folderName(bad) }
        }
    }

    @Test func linkOutsideArchiveIsRefused() throws {
        let t = try TempArchive(["a.mov": "1"]), other = try TempArchive([:])
        try FileManager.default.createDirectory(at: t.archive.url("Одобрено"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: t.archive.url("Одобрено/Чужая"), withDestinationURL: other.archive.root)
        #expect(throws: ArchiveError.self) { try t.archive.move("a.mov", to: "Одобрено/Чужая/a.mov") }
        #expect(t.exists("a.mov") && !other.exists("a.mov"))
        #expect(throws: ArchiveError.self) { try t.archive.move("a.mov", to: "Одобрено/Чужая/новая/a.mov") }
        #expect(!other.exists("новая"))
    }

    @Test func timelineNamesDoNotClash() {
        let a = Archive(root: URL(filePath: "/a"))
        #expect(Set([a.timelineURL(.all), a.timelineURL(.loose), a.timelineURL(.folder("без папки")), a.timelineURL(.folder("Без папки "))]).count == 4)
    }

    @Test func treeOrderAndOldManifest() throws {
        let paths = ["б/1.mov", "a.mov", "б/в/2.mov", "б/10.mov", "б/2.mov"]
        let clips = Archive.sorted(paths.map { Clip(path: $0, originalPath: $0, kind: .video) })
        #expect(clips.map(\.path) == ["a.mov", "б/1.mov", "б/2.mov", "б/10.mov", "б/в/2.mov"])
        let old = #"{"version":1,"about":"","updatedAt":"2026-12-01T00:00:00Z","clips":[]}"#
        let t = try TempArchive(["_Отбор/manifest.json": old])
        #expect(try t.archive.load().folders == nil)
    }

    @Test func markdownGroups() {
        var a = Clip(path: "Одобрено/Закат/a.mov", originalPath: "a.mov", kind: .video, status: .approved); a.folder = "Закат"
        let b = Clip(path: "Одобрено/b.mov", originalPath: "b.mov", kind: .video, status: .approved)
        let text = ManifestMarkdown.render([b, a], folders: ["Закат", "Пустая"])
        #expect(text.contains("- Папка «Закат»: 1") && !text.contains("Пустая"))
        #expect(text.range(of: "### Одобрено/Закат/a.mov")!.lowerBound < text.range(of: "### Одобрено/b.mov")!.lowerBound)
    }
}
