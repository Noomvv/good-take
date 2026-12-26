import Foundation

enum Timecode {
    /// ЧЧ:ММ:СС:КК от начала клипа, без пропуска кадров.
    static func string(_ seconds: Double, frameSeconds: Double) -> String {
        let fps = max(1, Int((1 / frameSeconds).rounded()))
        let total = max(0, frame(at: seconds, frameSeconds: frameSeconds))
        let s = total / fps
        return String(format: "%02d:%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60, total % fps)
    }

    /// Короткая длительность для списков: 0:07, 12:40, 1:02:03.
    static func short(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "–" }
        let s = max(0, Int(seconds.rounded()))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Номер кадра, который виден в этот момент. Сотая доля кадра прощает погрешность дробей.
    static func frame(at seconds: Double, frameSeconds: Double) -> Int {
        Int((seconds / frameSeconds + 0.01).rounded(.down))
    }

    /// Начало видимого кадра. В самом конце клипа на экране остаётся последний кадр.
    static func visibleFrame(_ seconds: Double, frameSeconds: Double, duration: Double) -> Double {
        let last = max(0, Int((duration / frameSeconds - 0.01).rounded(.up)) - 1)
        return Double(min(max(0, frame(at: seconds, frameSeconds: frameSeconds)), last)) * frameSeconds
    }

    /// Прижать время к ближайшей границе кадра.
    static func snap(_ seconds: Double, frameSeconds: Double) -> Double {
        (seconds / frameSeconds).rounded() * frameSeconds
    }
}

enum FrameRates {
    private static let standard: [Rational] = [
        Rational(1001, 24000), Rational(1, 24), Rational(1, 25), Rational(1001, 30000), Rational(1, 30),
        Rational(1001, 48000), Rational(1, 48), Rational(1, 50), Rational(1001, 60000), Rational(1, 60),
        Rational(1, 100), Rational(1001, 120000), Rational(1, 120), Rational(1, 200), Rational(1001, 240000), Rational(1, 240),
    ]

    /// Из чего выбирают частоту таймлайна.
    static let timeline: [Rational] = [
        Rational(1001, 24000), Rational(1, 24), Rational(1, 25), Rational(1001, 30000), Rational(1, 30), Rational(1, 50),
        Rational(1001, 60000), Rational(1, 60),
    ]
    /// Эти частоты Resolve тоже понимает. Предлагаем их, только если они встречаются в выгрузке чаще других.
    private static let rare: Set<Rational> = [
        Rational(1001, 48000), Rational(1, 48), Rational(1, 100), Rational(1001, 120000), Rational(1, 120),
    ]

    /// Частота таймлайна для клипа. Замедленную съёмку вроде 240 к/с Resolve таймлайном не откроет, для неё берём кратную из списка.
    static func timelineFrame(for frame: Rational) -> Rational {
        if timeline.contains(frame) || rare.contains(frame) { return frame }
        func ratio(_ other: Rational) -> Double { max(other.seconds / frame.seconds, frame.seconds / other.seconds) }
        let multiples = timeline.filter { abs(ratio($0) - ratio($0).rounded()) < 1e-6 }
        return (multiples.isEmpty ? timeline : multiples).min { ratio($0) < ratio($1) }!
    }

    /// 23,976 или 25.
    static func title(_ frame: Rational) -> String {
        (1 / frame.seconds).formatted(.number.precision(.fractionLength(0...3)).grouping(.never).locale(Locale(identifier: "ru_RU")))
    }

    /// Телефоны пишут с плавающей частотой (29.98, 59.96), монтажке нужна стандартная.
    static func frameDuration(fps: Double) -> Rational? {
        guard fps.isFinite, fps > 0.5 else { return nil }
        let best = standard.min { abs(1 / $0.seconds - fps) < abs(1 / $1.seconds - fps) }!
        if abs(1 / best.seconds - fps) / fps < 0.02 { return best }
        return Rational(1, Int64(max(1, fps.rounded())))
    }
}
