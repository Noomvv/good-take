import Foundation
import UniformTypeIdentifiers

struct ScannedFile: Equatable {
    var path: String
    var size: Int64
    var kind: MediaKind
}

struct ArchiveError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Работа с папкой архива на диске. Ничего не удаляет и не копирует: исходники только переименовываются внутри папки.
struct Archive {
    static let approvedFolder = "Одобрено"
    static let rejectedFolder = "Удалить"
    static let serviceFolder = "_Отбор"

    let root: URL

    var serviceURL: URL { root.appending(path: Archive.serviceFolder, directoryHint: .isDirectory) }
    var manifestURL: URL { serviceURL.appending(path: "manifest.json") }
    var markdownURL: URL { serviceURL.appending(path: "МАНИФЕСТ.md") }
    /// Таймлайн всего годного, того, что лежит вне папок, или одной папки.
    func timelineURL(_ scope: TimelineScope) -> URL {
        let name = switch scope {
        case .all: "Одобренное.fcpxml"
        // Без запятой: у папки может быть любое имя, в том числе «без папки».
        case .loose: "Одобренное без папки.fcpxml"
        case .folder(let name): "Одобренное, \(name).fcpxml"
        }
        return serviceURL.appending(path: name)
    }

    func url(_ relative: String) -> URL { root.appending(path: relative, directoryHint: .notDirectory) }

    // MARK: Пути

    static func status(ofPath path: String) -> Status {
        if path.hasPrefix(approvedFolder + "/") { return .approved }
        if path.hasPrefix(rejectedFolder + "/") { return .rejected }
        return .new
    }

    static func originalPath(ofPath path: String) -> String {
        for folder in [approvedFolder, rejectedFolder] where path.hasPrefix(folder + "/") {
            return String(path.dropFirst(folder.count + 1))
        }
        return path
    }

    /// Подпапки сохраняются, чтобы одинаковые имена с разных карт не сталкивались.
    /// В папке для готового структура исходников не нужна, там только сам файл.
    static func path(for original: String, status: Status, folder: String? = nil) -> String {
        switch status {
        case .new: original
        case .approved: approvedFolder + "/" + (folder.map { $0 + "/" + (original as NSString).lastPathComponent } ?? original)
        case .rejected: rejectedFolder + "/" + original
        }
    }

    /// В какой папке для готового лежит файл. nil: папка повторяет исходную или её нет.
    static func folder(ofPath path: String, original: String?, folders: [String]) -> String? {
        guard status(ofPath: path) == .approved else { return nil }
        let parent = (originalPath(ofPath: path) as NSString).deletingLastPathComponent
        if parent.isEmpty { return nil }
        if let original, parent == (original as NSString).deletingLastPathComponent { return nil }
        if let known = folders.first(where: { sameName($0, parent) }) { return known }
        // Клип с известным прошлым переложили в Finder в новую папку: она тоже становится папкой для готового.
        return original != nil && !parent.contains("/") ? parent : nil
    }

    static func sameName(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive]) == .orderedSame
    }

    /// Проверить имя новой папки. Только одно имя, без вложенности: папки для готового лежат прямо в «Одобрено».
    static func folderName(_ text: String) throws -> String {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        if name.isEmpty { throw ArchiveError("Напишите имя папки.") }
        if name.hasPrefix(".") { throw ArchiveError("Имя не может начинаться с точки: macOS скроет такую папку.") }
        if name.contains(where: { "/:\\".contains($0) || $0.isNewline }) || name.unicodeScalars.contains(where: { $0.value < 0x20 }) {
            throw ArchiveError("В имени нельзя использовать / : \\")
        }
        if name.utf8.count > 200 { throw ArchiveError("Слишком длинное имя.") }
        return name
    }

    // MARK: Поиск файлов

    private static let extraVideo: Set<String> = [
        "mov", "mp4", "m4v", "mkv", "webm", "avi", "mxf", "wmv", "flv", "braw", "r3d", "insv", "360",
        "mts", "m2ts", "mpg", "mpeg", "vob", "ogv", "3gp", "crm",
    ]
    private static let ignored: Set<String> = ["svg", "psd", "psb", "ai", "eps", "icns", "ico", "ts", "m3u", "m3u8", "mid", "midi"]

    static func kind(forExtension ext: String) -> MediaKind? {
        let ext = ext.lowercased()
        if ext.isEmpty || ignored.contains(ext) { return nil }
        if extraVideo.contains(ext) { return .video }
        guard let type = UTType(filenameExtension: ext) else { return nil }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .image) { return .photo }
        if type.conforms(to: .audio) { return .audio }
        return nil
    }

    func scan() throws -> [ScannedFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        var failure: Error?
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants, .producesRelativePathURLs],
            errorHandler: { url, error in
                // Одна недоступная подпапка не мешает остальным, а вот недоступный корень это ошибка.
                if url.standardizedFileURL.path == root.standardizedFileURL.path { failure = error }
                return true
            }
        ) else { throw ArchiveError("Не удалось прочитать папку «\(root.lastPathComponent)».") }

        var result: [ScannedFile] = []
        for case let url as URL in walker {
            let path = url.relativePath
            if path == Archive.serviceFolder { walker.skipDescendants(); continue }
            guard let kind = Archive.kind(forExtension: url.pathExtension),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true
            else { continue }
            result.append(ScannedFile(path: path, size: Int64(values.fileSize ?? 0), kind: kind))
        }
        if let failure { throw failure }
        return result
    }

    /// Свести манифест с тем, что реально лежит на диске: новые файлы добавить, перенесённые вручную найти,
    /// исчезнувшие пометить. Записи не выбрасываются.
    static func reconcile(_ clips: [Clip], with files: [ScannedFile], folders: [String] = []) -> [Clip] {
        var free = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var result = clips
        var lost: [Int] = []

        for i in result.indices {
            if let file = free.removeValue(forKey: result[i].path) {
                result[i].fileSize = file.size
                result[i].missing = nil
                // Папка главнее записи: файл мог вернуться туда, пока приложение было закрыто.
                result[i].status = status(ofPath: file.path)
            } else {
                lost.append(i)
            }
        }

        var adopted: Set<Int> = []
        func adopt(_ i: Int, _ file: ScannedFile) {
            adopted.insert(i)
            free.removeValue(forKey: file.path)
            result[i].path = file.path
            let before = result[i].status
            result[i].status = status(ofPath: file.path)
            result[i].missing = nil
            if result[i].status == .new {
                result[i].originalPath = file.path
                // Вернули руками из «Одобрено»: само обратно не поедет.
                if before != .new, !result[i].segments.isEmpty { result[i].held = true }
            }
            result[i].folder = folder(ofPath: file.path, original: result[i].originalPath, folders: folders)
        }

        // Сначала все известные места (перенос успел пройти, а манифест сохраниться не успел).
        for i in lost {
            let places = Status.allCases.map { path(for: result[i].originalPath, status: $0) }
                + folders.map { path(for: result[i].originalPath, status: .approved, folder: $0) }
            if let file = places.lazy.compactMap({ free[$0] }).first(where: { $0.size == result[i].fileSize }) {
                adopt(i, file)
            }
        }
        // Затем файл с тем же именем и размером, если он такой один.
        struct Key: Hashable { var name: String; var size: Int64 }
        let stillLost = lost.filter { !adopted.contains($0) }
        let candidates = Dictionary(grouping: free.values) { Key(name: ($0.path as NSString).lastPathComponent, size: $0.size) }
        let wanted = Dictionary(grouping: stillLost) { Key(name: result[$0].name, size: result[$0].fileSize) }
        for (key, indexes) in wanted {
            if indexes.count == 1, let found = candidates[key], found.count == 1 {
                adopt(indexes[0], found[0])
            } else {
                for i in indexes { result[i].missing = true }
            }
        }

        for file in free.values {
            // Папка для готового не часть исходной структуры, поэтому в исходный путь не попадает.
            let folder = folder(ofPath: file.path, original: nil, folders: folders)
            result.append(Clip(
                path: file.path,
                originalPath: folder == nil ? originalPath(ofPath: file.path) : (file.path as NSString).lastPathComponent,
                kind: file.kind, status: status(ofPath: file.path), folder: folder, fileSize: file.size
            ))
        }
        return sorted(result)
    }

    /// Порядок дерева папок: сначала файлы самой папки, затем её подпапки.
    static func sorted(_ clips: [Clip]) -> [Clip] {
        clips.map { ($0, $0.originalPath.components(separatedBy: "/")) }.sorted { a, b in
            for i in 0..<min(a.1.count, b.1.count) {
                let aIsFile = i == a.1.count - 1, bIsFile = i == b.1.count - 1
                if aIsFile != bIsFile { return aIsFile }
                let order = a.1[i].localizedStandardCompare(b.1[i])
                if order != .orderedSame { return order == .orderedAscending }
            }
            return a.0.path < b.0.path
        }.map(\.0)
    }

    // MARK: Перенос

    private static let sidecarExtensions: Set<String> = ["xmp", "aae", "thm", "lrf", "lrv", "srt", "xml"]

    /// Один переехавший файл.
    struct Step: Equatable {
        var from: String
        var to: String
        var reversed: Step { Step(from: to, to: from) }
    }

    /// Итог переноса: где теперь клип и какие спутники уехали. По этому списку отмена возвращает каждый файл на место.
    struct Moved {
        var path: String
        var extras: [Step]
    }

    private struct Extra {
        var path: String
        /// Хвост имени после имени клипа: «.SRT», «M01.XML».
        var suffix: String
        /// Назван полным именем клипа (C1.MP4.xmp), ни с кем не общий.
        var isOwn = false
        /// Точное место, если спутник едет не рядом с клипом.
        var fixed: String?
    }

    /// Спутники клипа (субтитры дрона, XMP, XML камеры) едут вместе с ним, если не общие с другим исходником.
    /// - yielding: файлы, которые уступают клипу общие спутники.
    private func sidecars(of path: String, yielding: Set<String> = []) -> [Extra] {
        let ns = path as NSString
        let folder = ns.deletingLastPathComponent
        let name = ns.lastPathComponent
        let stem = (name as NSString).deletingPathExtension
        let folderURL = folder.isEmpty ? root : root.appending(path: folder, directoryHint: .isDirectory)
        guard !stem.isEmpty, let names = try? FileManager.default.contentsOfDirectory(atPath: folderURL.path) else { return [] }

        let shared = names.contains { other in
            other != name && (other as NSString).deletingPathExtension == stem
                && Archive.kind(forExtension: (other as NSString).pathExtension) != nil
                && !yielding.contains((folder as NSString).appendingPathComponent(other))
        }
        return names.compactMap { other in
            let ext = (other as NSString).pathExtension.lowercased()
            guard other != name, !other.hasPrefix("."), Archive.sidecarExtensions.contains(ext) else { return nil }
            let otherStem = (other as NSString).deletingPathExtension
            // Sony пишет C0001.MP4 и C0001M01.XML; встречается и C0001.MP4.xmp.
            let isOwn = otherStem == name
            guard isOwn || (!shared && (otherStem == stem || (ext == "xml" && otherStem == stem + "M01"))) else { return nil }
            return Extra(path: (folder as NSString).appendingPathComponent(other), suffix: String(other.dropFirst(stem.count)), isOwn: isOwn)
        }
    }

    /// Перенести исходник (и спутники) внутри архива. Если место занято, к имени добавится номер.
    /// - twins: где лежат файлы той же съёмки (HEIC и MOV, RAW и JPG). С ними имя может совпадать, с чужими нет:
    ///   иначе потом не понять, чей спутник.
    /// - keeper: файл той же съёмки, который не в браке. Общие спутники уходят к нему, а не вместе с браком.
    ///
    /// Из «Удалить» клип забирает общие спутники с собой, даже если его пара остаётся там: папку потом очистят.
    func move(_ from: String, to wanted: String, twins: [String] = [], keeper: String? = nil) throws -> Moved {
        guard from != wanted else { return Moved(path: from, extras: []) }
        let leavesRejected = Archive.status(ofPath: from) == .rejected && Archive.status(ofPath: wanted) != .rejected
        let extras = sidecars(of: from, yielding: leavesRejected ? Set(twins) : []).map { extra in
            var extra = extra
            if let keeper, !extra.isOwn { extra.fixed = (keeper as NSString).deletingPathExtension + extra.suffix }
            return extra
        }
        return try carry(from, to: wanted, extras: extras, twins: Set(twins))
    }

    /// Отмена и повтор: клип возвращается на `wanted`, а из спутников едут только перечисленные.
    func restore(_ from: String, to wanted: String, extras: [Step]) throws -> Moved {
        let stem = (wanted as NSString).deletingPathExtension
        return try carry(from, to: wanted, extras: extras.map {
            $0.to.hasPrefix(stem) ? Extra(path: $0.from, suffix: String($0.to.dropFirst(stem.count))) : Extra(path: $0.from, suffix: "", fixed: $0.to)
        }, twins: nil)
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }

    /// Есть ли в папке чужой исходник с таким же именем без расширения.
    private func hasStranger(_ stem: String, in folder: String, twins: Set<String>) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.isEmpty ? root.path : url(folder).path)) ?? []
        return names.contains {
            let name = $0 as NSString
            return name.deletingPathExtension == stem && Archive.kind(forExtension: name.pathExtension) != nil
                && !twins.contains((folder as NSString).appendingPathComponent($0))
        }
    }

    private func carry(_ from: String, to wanted: String, extras: [Extra], twins: Set<String>?) throws -> Moved {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url(from).path) else {
            throw ArchiveError("Файл «\((from as NSString).lastPathComponent)» не найден. Возможно, его перенесли или отключён диск.")
        }
        let ns = wanted as NSString
        let folder = ns.deletingLastPathComponent
        let ext = ns.pathExtension
        let stem = (ns.lastPathComponent as NSString).deletingPathExtension
        let folderURL = folder.isEmpty ? root : root.appending(path: folder, directoryHint: .isDirectory)
        // Подпапка может оказаться ссылкой наружу. Исходники за пределы архива не уезжают, и папок там не появляется.
        var known = folder
        while !known.isEmpty, !exists(known) { known = (known as NSString).deletingLastPathComponent }
        let home = root.resolvingSymlinksInPath().path, place = known.isEmpty ? home : url(known).resolvingSymlinksInPath().path
        guard place == home || place.hasPrefix(home == "/" ? home : home + "/") else {
            throw ArchiveError("«\(folder)» ведёт за пределы архива, переносить туда нельзя.")
        }
        try fm.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let present = extras.filter { exists($0.path) }
        let beside = present.filter { $0.fixed == nil }
        // Отдельное место занято или пропало: спутник остаётся, где лежит.
        let apart = present.compactMap { extra in extra.fixed.map { Step(from: extra.path, to: $0) } }.filter {
            !exists($0.to) && (!$0.to.contains("/") || exists(($0.to as NSString).deletingLastPathComponent))
        }

        for attempt in 1...999 {
            let newStem = attempt == 1 ? stem : "\(stem) (\(attempt))"
            let target = (folder as NSString).appendingPathComponent(ext.isEmpty ? newStem : newStem + "." + ext)
            let plan = [Step(from: from, to: target)]
                + beside.map { Step(from: $0.path, to: (folder as NSString).appendingPathComponent(newStem + $0.suffix)) }
            if plan.contains(where: { exists($0.to) }) { continue }
            if let twins, hasStranger(newStem, in: folder, twins: twins.union([from])) { continue }

            var done: [Step] = []
            do {
                for step in plan + apart {
                    try rename(step.from, step.to)
                    done.append(step)
                }
            } catch {
                for step in done.reversed() { try? rename(step.to, step.from) }
                throw error
            }
            removeEmptyFolders(from: from)
            return Moved(path: target, extras: Array(done.dropFirst()))
        }
        throw ArchiveError("Не нашлось свободного имени для «\(ns.lastPathComponent)».")
    }

    /// Именно переименование: оно не копирует данные и никогда не затирает существующий файл.
    private func rename(_ from: String, _ to: String) throws {
        let a = url(from).path, b = url(to).path
        if renamex_np(a, b, UInt32(RENAME_EXCL)) == 0 { return }
        var code = errno
        if code == ENOTSUP || code == EINVAL {
            // exFAT и сетевые диски не знают RENAME_EXCL.
            if FileManager.default.fileExists(atPath: b) { code = EEXIST } else if Darwin.rename(a, b) == 0 { return } else { code = errno }
        }
        let name = (from as NSString).lastPathComponent
        switch code {
        case EXDEV: throw ArchiveError("«\(name)» лежит на другом диске, чем папка архива. Копировать исходники приложение не станет.")
        case EACCES, EPERM, EROFS: throw ArchiveError("Нет прав на перенос «\(name)».")
        default: throw ArchiveError("Не удалось перенести «\(name)»: \(String(cString: strerror(code))).")
        }
    }

    /// Убрать за собой пустые подпапки, но только внутри «Одобрено» и «Удалить». rmdir не тронет непустую папку.
    private func removeEmptyFolders(from path: String) {
        guard Archive.status(ofPath: path) != .new else { return }
        var folder = (path as NSString).deletingLastPathComponent
        while folder.contains("/") {
            guard rmdir(url(folder).path) == 0 else { return }
            folder = (folder as NSString).deletingLastPathComponent
        }
    }

    // MARK: Манифест

    func load() throws -> Manifest {
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return Manifest() }
        let data = try Data(contentsOf: manifestURL)
        struct Header: Decodable { var version: Int }
        if let header = try? JSONDecoder().decode(Header.self, from: data), header.version > Manifest.currentVersion {
            throw ArchiveError("Разметка создана более новой версией приложения. Обновите «Good Take», чтобы её не испортить.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Manifest.self, from: data)
        } catch {
            throw ArchiveError("Файл разметки повреждён: \(manifestURL.path). Приложение его не трогает. Исправьте или уберите файл и откройте папку снова.")
        }
    }

    func save(_ clips: [Clip], folders: [String] = [], timelineFrame: Rational? = nil) throws {
        try FileManager.default.createDirectory(at: serviceURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Manifest(folders: folders, timelineFrame: timelineFrame, clips: clips)).write(to: manifestURL, options: .atomic)
        try Data(ManifestMarkdown.render(clips, folders: folders).utf8).write(to: markdownURL, options: .atomic)
    }
}
