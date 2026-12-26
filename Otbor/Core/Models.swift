import Foundation

enum MediaKind: String, Codable {
    case video, photo, audio
}

/// Решение по клипу. Совпадает с тем, в какой папке лежит исходник.
enum Status: String, Codable, CaseIterable {
    case new, approved, rejected
}

/// Какое годное войдёт в таймлайн: всё, без папки или одна папка.
enum TimelineScope: Hashable { case all, loose, folder(String) }

/// Точное время дробью, чтобы не терять кадры на 23.976 и 29.97.
struct Rational: Codable, Equatable, Hashable {
    var num: Int64
    var den: Int64

    init(_ num: Int64, _ den: Int64 = 1) {
        let d = den == 0 ? 1 : den
        let g = max(1, Rational.gcd(abs(num), abs(d)))
        let sign: Int64 = d < 0 ? -1 : 1
        self.num = sign * num / g
        self.den = sign * d / g
    }

    var seconds: Double { Double(num) / Double(den) }

    static func gcd(_ a: Int64, _ b: Int64) -> Int64 { b == 0 ? a : gcd(b, a % b) }
    static func + (a: Rational, b: Rational) -> Rational {
        let g = max(1, gcd(a.den, b.den))
        return Rational(a.num * (b.den / g) + b.num * (a.den / g), a.den / g * b.den)
    }
    static func * (a: Rational, k: Int64) -> Rational { Rational(a.num * k, a.den) }
}

/// Одобренный кусок клипа. Сам файл не режется, это только пометка.
struct Segment: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Секунды от начала клипа. `end` не включается.
    var start: Double
    var end: Double
    var startTimecode = ""
    var endTimecode = ""
    var note = ""
    /// Пути кадров-превью относительно папки архива.
    var frames: [String] = []

    var duration: Double { end - start }
}

struct Clip: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Где файл лежит сейчас, относительно папки архива.
    var path: String
    /// Где файл лежал до сортировки. Сюда он вернётся при отмене.
    var originalPath: String
    var kind: MediaKind
    var status: Status = .new
    /// Папка внутри «Одобрено», куда клип положили при отборе. nil: лежит как в исходниках.
    var folder: String?
    /// Решение отменили: клип с отрезками остаётся в новых и сам не переезжает, пока его не тронут.
    var held: Bool?
    var fileSize: Int64 = 0
    var segments: [Segment] = []
    var note = ""
    /// Кадры для клипа, одобренного целиком (или уменьшенная копия фото).
    var frames: [String] = []

    var duration: Double?
    var width: Int?
    var height: Int?
    /// Длительность одного кадра в секундах.
    var frameDuration: Rational?
    /// Таймкод начала, записанный камерой, в секундах.
    var sourceStart: Rational?
    var hasAudio: Bool?
    /// false: macOS не умеет открывать этот формат.
    var playable: Bool?
    /// Длина посчитана по картинке. В старой разметке отметки нет, а длина бывает вместе с хвостом звука: такие видео читаем ещё раз.
    var pictureLength: Bool?
    /// Файл пропал с диска (например, папка «Удалить» уже очищена).
    var missing: Bool?

    var name: String { (path as NSString).lastPathComponent }
    var isMissing: Bool { missing == true }
    var needsProbe: Bool { !isMissing && (playable == nil || (kind == .video && playable == true && pictureLength != true)) }
    var isDraft: Bool { status == .new && !segments.isEmpty }
    var fps: Double { frameDuration.map { 1 / $0.seconds } ?? 25 }
    var frameSeconds: Double { frameDuration?.seconds ?? 0.04 }
}

struct Manifest: Codable {
    static let currentVersion = 1
    var version = Manifest.currentVersion
    var about = Manifest.aboutText
    var updatedAt = Date()
    /// Папки для готового по порядку: первая выбирается клавишей 1, вторая клавишей 2.
    var folders: [String]?
    /// Частота таймлайна, которую выбрали для этого архива: длительность одного кадра.
    var timelineFrame: Rational?
    var clips: [Clip] = []

    static let aboutText = """
    Разметка архива исходников, сделана человеком в приложении «Good Take». \
    Использовать можно только клипы со status = approved. Если у клипа есть segments, годятся только эти отрезки \
    (start и end в секундах от начала файла); если segments пуст, клип годен целиком. \
    folder: в какую папку человек положил клип (для чего он пригодится). \
    status = new: ещё не просмотрен, rejected: брак. Пути указаны относительно папки архива. \
    Сначала смотри кадры из frames, а не само видео. Файл ведёт приложение, вручную его не менять.
    """
}
