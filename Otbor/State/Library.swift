import AppKit
import Observation

struct Notice: Equatable, Identifiable {
    enum Tone { case approve, reject, neutral }
    let id = UUID()
    var text: String
    var tone: Tone = .neutral
}

/// Состояние открытого архива: клипы, выбор, решения, отмена, фоновые задачи.
@MainActor @Observable
final class Library {
    private(set) var archive: Archive?
    private(set) var clips: [Clip] = []
    private(set) var isScanning = false
    private(set) var framesInWork = 0
    private(set) var recent: [URL] = []

    var filter: Status = .new { didSet { if filter != oldValue { keepSelectionVisible() } } }
    var search = "" { didSet { if search != oldValue { keepSelectionVisible() } } }
    var selectedID: Clip.ID? { didSet { if selectedID != oldValue { clearMarks(); selectedSegmentID = nil } } }
    var selectedSegmentID: Segment.ID?
    var markIn: Double?
    var markOut: Double?
    var errorMessage: String?
    var notice: Notice?

    private struct Change {
        var title: String
        var before: Clip
        var after: Clip
    }
    private var undoStack: [Change] = []
    private var redoStack: [Change] = []

    @ObservationIgnored private var session = UUID()
    @ObservationIgnored private var moves = 0
    @ObservationIgnored private var touched = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    @ObservationIgnored private var frameQueue: [Clip.ID] = []

    private static let recentKey = "recentFolders"

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        recent = (defaults.stringArray(forKey: Self.recentKey) ?? []).map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    // MARK: Выборка

    var selected: Clip? { clips.first { $0.id == selectedID } }

    var visible: [Clip] {
        clips.filter {
            !$0.isMissing && $0.status == filter && (search.isEmpty || $0.path.localizedCaseInsensitiveContains(search)
                || $0.note.localizedCaseInsensitiveContains(search))
        }
    }

    func count(_ status: Status) -> Int { clips.count { !$0.isMissing && $0.status == status } }
    var undoTitle: String? { undoStack.last?.title }
    var redoTitle: String? { redoStack.last?.title }

    private func keepSelectionVisible() {
        let list = visible
        if !list.contains(where: { $0.id == selectedID }) { selectedID = list.first?.id }
    }

    func selectNeighbour(_ step: Int) {
        let list = visible
        guard let i = list.firstIndex(where: { $0.id == selectedID }) else { selectedID = list.first?.id; return }
        selectedID = list[min(max(0, i + step), list.count - 1)].id
    }

    // MARK: Открытие папки

    func open(_ chosen: URL) {
        // Если выбрали саму папку «Одобрено», открываем архив, которому она принадлежит.
        var url = chosen.standardizedFileURL
        let parent = url.deletingLastPathComponent()
        if [Archive.approvedFolder, Archive.rejectedFolder, Archive.serviceFolder].contains(url.lastPathComponent),
           FileManager.default.fileExists(atPath: Archive(root: parent).manifestURL.path) {
            url = parent
        }
        flush()
        probeTask?.cancel()
        session = UUID()
        frameQueue = []
        undoStack = []
        redoStack = []
        clips = []
        selectedID = nil
        search = ""
        touched = false

        let archive = Archive(root: url)
        do {
            let manifest = try archive.load()
            touched = !manifest.clips.isEmpty
            self.archive = archive
            clips = manifest.clips
            remember(url)
            rescan(initial: true)
        } catch {
            self.archive = nil
            errorMessage = error.localizedDescription
        }
    }

    private func remember(_ url: URL) {
        recent = Array(([url] + recent.filter { $0.path != url.path }).prefix(6))
        defaults.set(recent.map(\.path), forKey: Self.recentKey)
    }

    func rescan(initial: Bool = false) {
        guard let archive, !isScanning || initial else { return }
        isScanning = true
        let session = session, moves = moves
        Task {
            let result = await Task.detached(priority: .userInitiated) { Swift.Result { try archive.scan() } }.value
            guard session == self.session else { return }
            isScanning = false
            // Пока шёл обход, клип перенесли: список устарел, читаем заново.
            guard moves == self.moves else { rescan(); return }
            switch result {
            case .success(let files):
                let updated = Archive.reconcile(clips, with: files)
                if updated != clips {
                    clips = updated
                    if touched { saveSoon() }
                }
                if initial, visible.isEmpty, count(.approved) > 0 { filter = .approved } else if initial { filter = .new }
                keepSelectionVisible()
                probeMissing()
                for clip in clips where needsFrames(clip) { queueFrames(clip.id) }
            case .failure(let error):
                errorMessage = "Не удалось прочитать папку: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Решения

    func approve() {
        guard let clip = selected else { return }
        if clip.status == .approved { selectNeighbour(1); return }
        decide(clip, .approved)
    }

    func reject() {
        guard let clip = selected else { return }
        if clip.status == .rejected { selectNeighbour(1); return }
        decide(clip, .rejected)
    }

    func returnToNew() {
        guard let clip = selected, clip.status != .new else { return }
        decide(clip, .new)
    }

    private func decide(_ clip: Clip, _ status: Status) {
        guard let archive else { return }
        let list = visible
        let index = list.firstIndex { $0.id == clip.id }
        let next = index.flatMap { i in i + 1 < list.count ? list[i + 1] : (i > 0 ? list[i - 1] : nil) }

        var after = clip
        after.status = status
        do {
            after.path = try archive.move(clip.path, to: Archive.path(for: clip.originalPath, status: status))
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let title = switch status {
        case .approved: "Одобрение"
        case .rejected: "Брак"
        case .new: "Возврат"
        }
        moves += 1
        store(after)
        push(Change(title: title, before: clip, after: after))
        selectedID = next?.id
        notice = switch status {
        case .approved: Notice(text: "«\(clip.name)» в папке «\(Archive.approvedFolder)»", tone: .approve)
        case .rejected: Notice(text: "«\(clip.name)» в папке «\(Archive.rejectedFolder)»", tone: .reject)
        case .new: Notice(text: "«\(clip.name)» снова среди новых")
        }
        queueFrames(clip.id)
        saveNow()
    }

    // MARK: Отрезки

    func clearMarks() { markIn = nil; markOut = nil }

    func setIn(_ time: Double) {
        guard canMark else { return }
        markIn = time
        if let out = markOut, out <= time { markOut = nil }
    }

    /// Кадр под курсором входит в отрезок, поэтому конец сдвигается на кадр дальше.
    func setOut(_ time: Double) {
        guard canMark, let clip = selected, let duration = clip.duration else { return }
        let end = min(duration, time + clip.frameSeconds)
        markOut = end
        if let start = markIn, start >= end { markIn = nil }
    }

    var canMark: Bool {
        guard let clip = selected else { return false }
        return clip.kind != .photo && clip.playable == true && (clip.duration ?? 0) > 0
    }

    var hasMarks: Bool { markIn != nil || markOut != nil }

    /// Сохранить отмеченный отрезок. Если нет одной из границ, берём текущее место или начало клипа.
    func saveSegment(at time: Double) {
        guard hasMarks, canMark, let clip = selected, let duration = clip.duration else { return }
        let start = markIn ?? 0
        let end = markOut ?? min(duration, time + clip.frameSeconds)
        guard end - start >= clip.frameSeconds * 0.5 else {
            notice = Notice(text: "Конец отрезка раньше начала")
            return
        }
        var after = clip
        let segment = stamped(Segment(start: start, end: end), clip)
        after.segments = (after.segments + [segment]).sorted { $0.start < $1.start }
        commit("Добавление отрезка", clip, after)
        clearMarks()
        selectedSegmentID = segment.id
        notice = Notice(text: "Отрезок сохранён: \(Timecode.short(segment.duration))", tone: .approve)
    }

    func resizeSegment(_ id: Segment.ID, start: Double, end: Double) {
        guard let clip = selected, let i = clip.segments.firstIndex(where: { $0.id == id }) else { return }
        var after = clip
        after.segments[i].start = start
        after.segments[i].end = end
        after.segments[i].frames = []
        after.segments[i] = stamped(after.segments[i], clip)
        guard after.segments[i].start != clip.segments[i].start || after.segments[i].end != clip.segments[i].end else { return }
        after.segments.sort { $0.start < $1.start }
        commit("Изменение отрезка", clip, after)
    }

    func deleteSegment(_ id: Segment.ID) {
        guard let clip = selected else { return }
        var after = clip
        after.segments.removeAll { $0.id == id }
        guard after.segments.count < clip.segments.count else { return }
        commit("Удаление отрезка", clip, after)
        if selectedSegmentID == id { selectedSegmentID = nil }
    }

    private func stamped(_ segment: Segment, _ clip: Clip) -> Segment {
        var segment = segment
        let limit = clip.duration ?? segment.end
        segment.start = max(0, Timecode.snap(segment.start, frameSeconds: clip.frameSeconds))
        segment.end = min(limit, Timecode.snap(segment.end, frameSeconds: clip.frameSeconds))
        segment.startTimecode = Timecode.string(segment.start, frameSeconds: clip.frameSeconds)
        segment.endTimecode = Timecode.string(segment.end, frameSeconds: clip.frameSeconds)
        return segment
    }

    private func commit(_ title: String, _ before: Clip, _ after: Clip) {
        store(after)
        push(Change(title: title, before: before, after: after))
        if after.status == .approved { queueFrames(after.id) }
        saveNow()
    }

    // MARK: Заметки (у текстовых полей своя отмена)

    func setNote(_ text: String, clip id: Clip.ID) {
        guard let i = clips.firstIndex(where: { $0.id == id }), clips[i].note != text else { return }
        clips[i].note = text
        touched = true
        saveSoon()
    }

    func setNote(_ text: String, segment: Segment.ID, clip id: Clip.ID) {
        guard let i = clips.firstIndex(where: { $0.id == id }),
              let j = clips[i].segments.firstIndex(where: { $0.id == segment }), clips[i].segments[j].note != text else { return }
        clips[i].segments[j].note = text
        touched = true
        saveSoon()
    }

    // MARK: Отмена

    private func push(_ change: Change) {
        undoStack.append(change)
        redoStack = []
    }

    func undo() {
        guard let change = undoStack.last, restore(change.before, from: change.after) else { return }
        redoStack.append(undoStack.removeLast())
        notice = Notice(text: "Отменено: \(change.title.lowercased())")
    }

    func redo() {
        guard let change = redoStack.last, restore(change.after, from: change.before) else { return }
        undoStack.append(redoStack.removeLast())
        notice = Notice(text: "Повторено: \(change.title.lowercased())")
    }

    private func restore(_ target: Clip, from source: Clip) -> Bool {
        guard let archive, let current = clips.first(where: { $0.id == target.id }) else { return false }
        var result = current
        if target.status != source.status, current.status != target.status {
            do {
                result.path = try archive.move(current.path, to: Archive.path(for: current.originalPath, status: target.status))
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
            result.status = target.status
            moves += 1
        }
        // Заметки, написанные позже, отмена не стирает.
        result.segments = target.segments.map { old in
            var segment = old
            if let now = current.segments.first(where: { $0.id == old.id }) { segment.note = now.note }
            segment.frames = []
            return segment
        }
        store(result)
        queueFrames(result.id)
        saveNow()
        search = ""
        filter = result.status
        selectedID = result.id
        clearMarks()
        return true
    }

    private func store(_ clip: Clip) {
        guard let i = clips.firstIndex(where: { $0.id == clip.id }) else { return }
        clips[i] = clip
        touched = true
    }

    // MARK: Сохранение

    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard let archive, touched else { return }
        do {
            try archive.save(clips)
        } catch {
            errorMessage = "Разметка не сохранилась: \(error.localizedDescription)"
        }
    }

    func flush() {
        if saveTask != nil { saveNow() }
    }

    // MARK: Фоновые задачи

    private func probeMissing() {
        probeTask?.cancel()
        guard let archive else { return }
        let session = session
        probeTask = Task {
            // Выбранный клип важнее остальных, его показывают прямо сейчас.
            while !Task.isCancelled {
                let pending = clips.filter { $0.playable == nil && !$0.isMissing }
                guard !pending.isEmpty else { return }
                let batch = ([selected].compactMap { $0 }.filter { $0.playable == nil && !$0.isMissing }
                    + pending.filter { $0.id != selectedID }).prefix(4)
                await withTaskGroup(of: (Clip.ID, String, MediaInfo).self) { group in
                    for clip in batch {
                        group.addTask { (clip.id, clip.path, await MediaProbe.info(archive.url(clip.path), kind: clip.kind)) }
                    }
                    for await (id, path, info) in group {
                        // Если файл успели перенести, результат мог быть ложным: прочитаем ещё раз.
                        guard session == self.session, let i = clips.firstIndex(where: { $0.id == id }), clips[i].path == path else { continue }
                        clips[i].duration = info.duration
                        clips[i].width = info.width
                        clips[i].height = info.height
                        clips[i].frameDuration = info.frameDuration
                        clips[i].sourceStart = info.sourceStart
                        clips[i].hasAudio = info.hasAudio
                        clips[i].playable = info.playable
                        if clips[i].status == .approved { queueFrames(id) }
                    }
                }
                guard session == self.session else { return }
                if touched, saveTask == nil { saveSoon() }
            }
        }
    }

    private func needsFrames(_ clip: Clip) -> Bool {
        guard clip.status == .approved, clip.playable == true, clip.kind != .audio, !clip.isMissing else { return false }
        return clip.segments.isEmpty ? clip.frames.isEmpty : clip.segments.contains { $0.frames.isEmpty }
    }

    private func queueFrames(_ id: Clip.ID) {
        if !frameQueue.contains(id) { frameQueue.append(id) }
        framesInWork = frameQueue.count
        guard frameTask == nil else { return }
        frameTask = Task {
            while !frameQueue.isEmpty {
                let id = frameQueue.removeFirst()
                framesInWork = frameQueue.count + 1
                guard let archive, let clip = clips.first(where: { $0.id == id }), clip.playable != nil else { continue }
                let session = session
                let done = await Task.detached(priority: .utility) { await FrameExtractor.sync(clip, archive: archive) }.value
                guard session == self.session, let i = clips.firstIndex(where: { $0.id == id }) else { continue }
                let same = clips[i].path == clip.path
                    && clips[i].segments.map { [$0.start, $0.end] } == clip.segments.map { [$0.start, $0.end] }
                guard same else {
                    if !frameQueue.contains(id) { frameQueue.append(id) }
                    continue
                }
                clips[i].frames = done.frames
                for j in clips[i].segments.indices { clips[i].segments[j].frames = done.segments[j].frames }
                saveSoon()
            }
            framesInWork = 0
            frameTask = nil
        }
    }

    // MARK: Экспорт

    func exportTimeline() {
        guard let archive else { return }
        let result = FCPXML.make(clips, root: archive.root, name: archive.root.lastPathComponent)
        guard result.segmentCount > 0 else {
            errorMessage = result.skipped.isEmpty
                ? "Пока нет одобренных видео, экспортировать нечего."
                : "Одобренные видео не удалось прочитать: macOS не знает их формат. Добавьте их в Resolve вручную."
            return
        }
        do {
            try FileManager.default.createDirectory(at: archive.serviceURL, withIntermediateDirectories: true)
            try Data(result.xml.utf8).write(to: archive.timelineURL, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([archive.timelineURL])
            var text = "Таймлайн готов, отрезков: \(result.segmentCount)"
            if !result.skipped.isEmpty { text += ", не вошло клипов: \(result.skipped.count)" }
            notice = Notice(text: text, tone: .approve)
        } catch {
            errorMessage = "Не удалось записать таймлайн: \(error.localizedDescription)"
        }
    }

    func revealSelected() {
        guard let archive else { return }
        NSWorkspace.shared.activateFileViewerSelecting([selected.map { archive.url($0.path) } ?? archive.root])
    }
}
