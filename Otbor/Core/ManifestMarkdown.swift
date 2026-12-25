import Foundation

/// Короткая версия манифеста, которую Claude читает первой: только одобренное, без технических полей.
enum ManifestMarkdown {
    static func render(_ clips: [Clip], folders: [String] = []) -> String {
        let present = clips.filter { !$0.isMissing }
        let approved = present.filter { $0.status == .approved }
        let rejected = present.count { $0.status == .rejected }
        let new = present.count { $0.status == .new }

        var out = """
        # Одобренные исходники

        Разметку сделал человек в приложении «Good Take». Как с ней работать:

        - Используй только клипы из этого списка. Остальные файлы в папке не открывай: они не просмотрены или забракованы.
        - Если у клипа перечислены отрезки, годятся только они. Время указано в секундах от начала файла, конец не включается.
        - Содержание смотри по кадрам-превью, а не по самому видео. Время кадра записано в его имени (чч-мм-сс.мс).
        - Исходники не режь, не перемещай и не изменяй. Этот файл и `manifest.json` ведёт приложение, вручную их не правь.
        - Все пути даны относительно папки архива. Полные данные лежат в `\(Archive.serviceFolder)/manifest.json`.

        Одобрено: \(approved.count). Не просмотрено: \(new). Брак: \(rejected).

        """

        let groups = group(approved, folders)
        if !folders.isEmpty {
            out += "\nЧеловек разложил годное по папкам, имя папки говорит, для чего клип:\n\n"
            for item in groups { out += "- \(title(item.folder)): \(item.clips.count)\n" }
        }
        for item in groups {
            if !folders.isEmpty { out += "\n## \(title(item.folder))\n" }
            for clip in item.clips { out += describe(clip) }
        }
        return out
    }

    private static func title(_ folder: String?) -> String { folder.map { "Папка «\(line($0))»" } ?? "Без отдельной папки" }

    /// Годное по папкам в порядке их цифр, в конце то, что лежит как в исходниках.
    static func group(_ clips: [Clip], _ folders: [String]) -> [(folder: String?, clips: [Clip])] {
        let byFolder = Dictionary(grouping: clips, by: \.folder)
        let extra = byFolder.keys.compactMap { $0 }.filter { !folders.contains($0) }.sorted()
        return ((folders + extra).map { Optional($0) } + [nil]).compactMap { name in byFolder[name].map { (name, $0) } }
    }

    private static func describe(_ clip: Clip) -> String {
        var out = "\n### \(line(clip.path))\n\n"
        var facts: [String] = []
        switch clip.kind {
        case .video: facts.append("видео")
        case .photo: facts.append("фото")
        case .audio: facts.append("звук")
        }
        if let d = clip.duration { facts.append("\(number(d)) с") }
        if let w = clip.width, let h = clip.height { facts.append("\(w)×\(h)") }
        if clip.kind == .video, clip.frameDuration != nil { facts.append("\(number(clip.fps)) к/с") }
        if clip.kind == .video, clip.hasAudio == false { facts.append("без звука") }
        out += facts.joined(separator: ", ") + "\n"
        if !clip.note.isEmpty { out += "\nЗаметка: \(line(clip.note))\n" }

        if clip.segments.isEmpty {
            if clip.kind != .photo { out += "\nГоден целиком.\n" }
            if !clip.frames.isEmpty { out += "\nКадры: \(frames(clip.frames))\n" }
        } else {
            out += "\n"
            for (i, s) in clip.segments.enumerated() {
                out += "\(i + 1). \(number(s.start)) – \(number(s.end)) с (\(s.startTimecode) – \(s.endTimecode))"
                if !s.note.isEmpty { out += ". \(line(s.note))" }
                out += "\n"
                if !s.frames.isEmpty { out += "   Кадры: \(frames(s.frames))\n" }
            }
        }
        return out
    }

    private static func frames(_ paths: [String]) -> String {
        paths.map { "`\($0)`" }.joined(separator: ", ")
    }

    private static func line(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ")
    }

    private static func number(_ value: Double) -> String {
        let text = String(format: "%.2f", value)
        return text.replacing(/\.?0+$/, with: "")
    }
}
