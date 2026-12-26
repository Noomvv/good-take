import AppKit
import Observation

struct Notice: Equatable, Identifiable {
    enum Tone { case approve, reject, neutral }
    let id = UUID()
    var text: String
    var tone: Tone = .neutral
    /// Показать кнопку «Вернуть».
    var undoable = false
}

/// Состояние открытого архива: клипы, выбор, решения, отмена, фоновые задачи.
@MainActor @Observable
final class Library {
    private(set) var archive: Archive?
    private(set) var clips: [Clip] = []
    /// Папки для готового в порядке их цифр.
    private(set) var folders: [String] = []
    private(set) var isScanning = false
    private(set) var framesInWork = 0
    private(set) var recent: [RecentArchive] = []
    /// false: показан экран структуры папки, отбор ещё не начали.
    private(set) var isStarted = false

    var filter: Status = .new { didSet { if filter != oldValue { keepSelectionVisible() } } }
    var search = "" { didSet { if search != oldValue { keepSelectionVisible() } } }
    var selectedID: Clip.ID? {
        didSet {
            guard selectedID != oldValue else { return }
            leave(oldValue)
            clearMarks()
            selectedSegmentID = nil
            folderQuery = nil
        }
    }
    var selectedSegmentID: Segment.ID?
    var markIn: Double?
    var markOut: Double?
    var errorMessage: String?
    var notice: Notice?
    /// Текст в поле «В какую папку». nil: поле закрыто.
    var folderQuery: String? {
        didSet {
            if folderQuery != oldValue { folderChoice = 0 }
            if oldValue == nil, folderQuery != nil { folderField.open() }
            if folderQuery == nil { folderField.settle() }
        }
    }
    @ObservationIgnored let folderField = FieldLink()
    @ObservationIgnored let searchField = FieldLink()
    private(set) var folderChoice = 0
    /// Курсор стоит в поле папки: стрелки выбирают вариант, а не клип.
    var folderFieldActive: Bool { folderField.isFocused }
    /// Таймлайн, который собираются сохранить: что войдёт и с какой частотой кадров.
    struct TimelineDraft: Equatable {
        var scope: TimelineScope
        var rates: FCPXML.Rates
        var options: [Rational]
        private(set) var frame: Rational
        /// Частоту выбрали сами, её надо запомнить.
        private(set) var isPicked = false

        init(scope: TimelineScope, rates: FCPXML.Rates, remembered: Rational?) {
            self.scope = scope
            self.rates = rates
            frame = remembered ?? rates.usual
            options = Set(FrameRates.timeline + [rates.usual, frame]).sorted { $0.seconds > $1.seconds }
        }

        mutating func pick(_ frame: Rational) {
            self.frame = frame
            isPicked = true
        }

        mutating func move(_ step: Int) {
            guard let i = options.firstIndex(of: frame), options.indices.contains(i + step) else { return }
            pick(options[i + step])
        }
    }
    var timelineDraft: TimelineDraft?
    /// Частота, которую выбрали для этого архива в прошлый раз.
    @ObservationIgnored private var timelineFrame: Rational?
    /// Чёрный фон вместо размытого кадра, запоминается.
    var blackBackground: Bool { didSet { defaults.set(blackBackground, forKey: "blackBackground") } }
    /// Куда только что положили клип, чтобы отметить это на карточке папки.
    struct Placed: Equatable { var id = UUID(); var folder: String? }
    var lastPlaced: Placed?

    private struct Change {
        var title: String
        var before: Clip
        var after: Clip
        /// Спутники, которые уехали вместе с клипом при последнем переносе.
        var extras: [Archive.Step] = []
    }
    private var undoStack: [Change] = []
    private var redoStack: [Change] = []

    @ObservationIgnored private var session = UUID()
    @ObservationIgnored private var moves = 0
    /// Есть что хранить. Пока false, просмотр чужой папки ничего на диск не пишет, в том числе кадры-превью.
    @ObservationIgnored private var touched = false {
        didSet { if touched, !oldValue { for clip in clips where needsFrames(clip) { queueFrames(clip.id) } } }
    }
    @ObservationIgnored private var isRestoring = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    /// Раньше читались, а сейчас не вышло: прежние данные остаются, ещё одна попытка при следующем открытии.
    @ObservationIgnored private var unread: Set<Clip.ID> = []
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    @ObservationIgnored private var frameQueue: [Clip.ID] = []

    private static let recentKey = "recentArchives"

    @ObservationIgnored private let defaults: UserDefaults
    /// Тесты подменяют, чтобы не открывать Finder.
    @ObservationIgnored var showInFinder: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        blackBackground = defaults.bool(forKey: "blackBackground")
        if let data = defaults.data(forKey: Self.recentKey), let list = try? JSONDecoder().decode([RecentArchive].self, from: data) {
            recent = list
        }
    }

    // MARK: Выборка

    var selected: Clip? { clips.first { $0.id == selectedID } }

    var visible: [Clip] {
        let list = clips.filter {
            !$0.isMissing && $0.status == filter && (search.isEmpty || $0.path.localizedCaseInsensitiveContains(search)
                || $0.note.localizedCaseInsensitiveContains(search))
        }
        return filter == .approved ? ManifestMarkdown.group(list, folders).flatMap(\.clips) : list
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
        // Дальше идти некуда, но размеченный клип всё равно пора забрать.
        if step > 0, i == list.count - 1, list[i].status == .new, list[i].held != true, !list[i].segments.isEmpty || hasFullMarks {
            selectedID = i > 0 ? list[i - 1].id : nil
            return
        }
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
        close()
        probeTask?.cancel()
        session = UUID()
        frameQueue = []
        unread = []
        undoStack = []
        redoStack = []
        clips = []
        folders = []
        timelineDraft = nil
        timelineFrame = nil
        lastPlaced = nil
        notice = nil
        selectedID = nil
        search = ""
        touched = false

        let archive = Archive(root: url)
        do {
            let manifest = try archive.load()
            touched = !manifest.clips.isEmpty || manifest.folders?.isEmpty == false
            self.archive = archive
            clips = manifest.clips
            folders = manifest.folders ?? []
            timelineFrame = manifest.timelineFrame
            isStarted = clips.contains { $0.status != .new || !$0.segments.isEmpty }
            remember()
            rescan(initial: true)
        } catch {
            self.archive = nil
            isStarted = false
            errorMessage = error.localizedDescription
        }
    }

    /// Начать отбор с экрана структуры.
    func start() {
        guard archive != nil else { return }
        isStarted = true
        keepSelectionVisible()
    }

    private func remember() {
        guard let archive else { return }
        let path = archive.root.path
        var item = recent.first { $0.path == path } ?? RecentArchive(path: path)
        let present = clips.filter { !$0.isMissing }
        if !present.isEmpty {
            item.total = present.count
            item.left = count(.new)
            item.approved = count(.approved)
            item.rejected = count(.rejected)
            item.begun = item.left < item.total || present.contains { !$0.segments.isEmpty }
            item.cover = (present.first { $0.status == .approved && $0.kind != .audio } ?? present.first { $0.kind != .audio && $0.status != .rejected })?.path
        }
        recent = Array(([item] + recent.filter { $0.path != path }).prefix(8))
        defaults.set(try? JSONEncoder().encode(recent), forKey: Self.recentKey)
    }

    func forget(_ item: RecentArchive) {
        recent.removeAll { $0 == item }
        defaults.set(try? JSONEncoder().encode(recent), forKey: Self.recentKey)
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
                let updated = Archive.reconcile(clips, with: files, folders: folders)
                if updated != clips {
                    clips = updated
                    // Папки, которые завели прямо в Finder.
                    for name in Set(updated.compactMap(\.folder)).sorted() where !folders.contains(name) { folders.append(name) }
                    if touched { saveSoon() }
                }
                if initial, visible.isEmpty, count(.approved) > 0 { filter = .approved } else if initial { filter = .new }
                keepSelectionVisible()
                remember()
                probeMissing()
                for clip in clips where needsFrames(clip) { queueFrames(clip.id) }
            case .failure(let error):
                errorMessage = "Не удалось прочитать папку: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Папки для готового

    /// Цифра на клавиатуре, если папке она досталась.
    func digit(of folder: String) -> Int? {
        folders.firstIndex(of: folder).flatMap { $0 < 9 ? $0 + 1 : nil }
    }

    func count(inFolder folder: String?) -> Int { clips.count { !$0.isMissing && $0.status == .approved && $0.folder == folder } }

    /// Завести папку. Если такая уже есть (регистр не важен), вернётся она. На диске папка появится с первым клипом.
    @discardableResult func addFolder(_ text: String) -> String? {
        guard archive != nil else { return nil }
        do {
            let name = try Archive.folderName(text)
            if let known = folders.first(where: { Archive.sameName($0, name) }) { return known }
            folders.append(name)
            touched = true
            saveNow()
            return name
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Убрать можно только пустую папку из списка. Файлы это не трогает.
    func removeFolder(_ name: String) {
        guard count(inFolder: name) == 0 else { return }
        folders.removeAll { $0 == name }
        saveNow()
    }

    /// Повторный ⌘F возвращает курсор в открытый поиск.
    func openSearch(_ isOpen: inout Bool) {
        if isOpen, searchField.focus(selectAll: true) { return }
        searchField.open()
        isOpen = true
    }

    /// Подходящие папки и предложение создать новую. Enter выбирает `folderChoice`.
    var folderOptions: [FolderOption] {
        guard let query = folderQuery else { return [] }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return folders.map { .existing($0) } }
        let matches = folders.filter { $0.localizedCaseInsensitiveContains(text) }
        let exact = folders.first { Archive.sameName($0, text.precomposedStringWithCanonicalMapping) }
        let known = ([exact].compactMap { $0 } + matches.filter { $0 != exact }).map { FolderOption.existing($0) }
        guard exact == nil, let name = try? Archive.folderName(text) else { return known }
        return known + [.create(name)]
    }

    /// Почему имя не подходит.
    var folderProblem: String? {
        guard let query = folderQuery, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, folderOptions.isEmpty else { return nil }
        do { _ = try Archive.folderName(query); return nil } catch { return error.localizedDescription }
    }

    func moveFolderChoice(_ step: Int) {
        folderChoice = min(max(0, folderChoice + step), max(0, folderOptions.count - 1))
    }

    /// Положить клип в выбранный вариант. Новая папка сразу получает следующую цифру.
    func choose(_ option: FolderOption? = nil) {
        let options = folderOptions
        guard let option = option ?? (options.indices.contains(folderChoice) ? options[folderChoice] : nil) else { return }
        guard let name = addFolder(option.name) else { return }
        folderQuery = nil
        place(in: name)
    }

    /// Левая панель для текущей вкладки.
    var tree: [FolderNode] {
        let list = visible
        return filter == .approved
            ? FolderNode.destinations(ManifestMarkdown.group(list, folders), folders: folders, keepAll: search.isEmpty)
            : FolderNode.sources(clips, visible: list, keepAll: filter == .new && search.isEmpty)
    }

    /// Папка, в которой левая панель показывает этот клип.
    func treeID(of clip: Clip) -> String {
        clip.status == .approved ? clip.folder.map { "/" + $0 } ?? "" : (clip.originalPath as NSString).deletingLastPathComponent
    }

    // MARK: Решения

    /// Enter: одобрить и оставить структуру папок. Уже одобренный клип просто листает дальше.
    func approve() {
        guard let clip = selected else { return }
        if clip.status == .approved { selectNeighbour(1) } else { place(in: nil) }
    }

    /// Положить клип в папку для готового (nil: «как лежит»). Работает и для уже одобренных.
    func place(in folder: String?) {
        guard isStarted, selected != nil else { return }
        saveFullMarks()
        guard let clip = selected else { return }
        if clip.status == .approved, clip.folder == folder { selectNeighbour(1); return }
        decide(clip, .approved, folder: folder)
    }

    func place(digit: Int) {
        guard folders.indices.contains(digit - 1) else {
            notice = Notice(text: "Папки с цифрой \(digit) ещё нет, новую можно создать клавишей F")
            return
        }
        place(in: folders[digit - 1])
    }

    func reject() {
        guard isStarted, let clip = selected else { return }
        if clip.status == .rejected { selectNeighbour(1); return }
        decide(clip, .rejected)
    }

    func returnToNew() {
        guard isStarted, selected?.status ?? .new != .new else { return }
        // Отмеченный кусок сохраняем до возврата: иначе он сохранился бы при уходе и снова одобрил клип.
        saveFullMarks()
        guard let clip = selected else { return }
        decide(clip, .new)
    }

    private func decide(_ clip: Clip, _ status: Status, folder: String? = nil) {
        let list = visible
        let index = list.firstIndex { $0.id == clip.id }
        let next = index.flatMap { i in i + 1 < list.count ? list[i + 1] : (i > 0 ? list[i - 1] : nil) }
        if carry(clip, to: status, folder: folder) { selectedID = next?.id }
    }

    /// Файлы той же съёмки: лежали рядом под одним именем с разными расширениями.
    private func twins(of clip: Clip) -> [Clip] {
        let stem = (clip.originalPath as NSString).deletingPathExtension
        return clips.filter { $0.id != clip.id && $0.originalPath != clip.originalPath && !$0.isMissing && ($0.originalPath as NSString).deletingPathExtension == stem }
    }

    /// Перенос по правилам для спутников. Пока в паре есть не брак, общие спутники остаются у него: сначала у одобренного, потом у нового.
    private func move(_ clip: Clip, to path: String, _ status: Status, in archive: Archive) throws -> Archive.Moved {
        let twins = twins(of: clip)
        let keeper = twins.first { $0.status == .approved } ?? twins.first { $0.status == .new }
        return try archive.move(clip.path, to: path, twins: twins.map(\.path), keeper: status == .rejected ? keeper?.path : nil)
    }

    /// Сам перенос, выбор не меняет.
    private func carry(_ clip: Clip, to status: Status, folder: String? = nil) -> Bool {
        guard let archive else { return false }
        var after = clip
        after.status = status
        after.folder = folder
        // Вернули в новые: пока клип не тронут, сам он обратно не уедет.
        after.held = status == .new && !clip.segments.isEmpty ? true : nil
        let moved: Archive.Moved
        do {
            moved = try move(clip, to: Archive.path(for: clip.originalPath, status: status, folder: folder), status, in: archive)
            after.path = moved.path
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        let title = switch status {
        case .approved: clip.status == .approved ? "Смена папки" : "Одобрение"
        case .rejected: "Брак"
        case .new: "Возврат"
        }
        moves += 1
        store(after)
        push(Change(title: title, before: clip, after: after, extras: moved.extras))
        notice = switch status {
        case .approved: Notice(text: "\(clip.name) теперь в «\(folder ?? Archive.approvedFolder)»", tone: .approve, undoable: true)
        case .rejected: Notice(text: "\(clip.name) теперь в «\(Archive.rejectedFolder)»", tone: .reject, undoable: true)
        case .new: Notice(text: "\(clip.name) снова среди новых")
        }
        lastPlaced = status == .approved ? Placed(folder: folder) : nil
        queueFrames(clip.id)
        saveNow()
        return true
    }

    /// Клип с отрезками одобрен самим фактом разметки: переезжает, когда от него уходят.
    private func leave(_ id: Clip.ID?) {
        guard !isRestoring, let id, let clip = clips.first(where: { $0.id == id }), clip.status != .rejected, !clip.isMissing else { return }
        saveFullMarks(of: clip)
        guard let clip = clips.first(where: { $0.id == id }), clip.status == .new, !clip.segments.isEmpty, clip.held != true else { return }
        _ = carry(clip, to: .approved)
    }

    // MARK: Отрезки

    func clearMarks() { markIn = nil; markOut = nil }

    func setIn(_ time: Double) {
        guard canMark, let clip = selected, let duration = clip.duration else { return }
        let start = Timecode.visibleFrame(time, frameSeconds: clip.frameSeconds, duration: duration)
        markIn = start
        if let out = markOut, out <= start { markOut = nil }
    }

    /// Кадр под курсором входит в отрезок, поэтому конец сдвигается на кадр дальше.
    func setOut(_ time: Double) {
        guard canMark, let clip = selected, let duration = clip.duration else { return }
        let end = endOfFrame(time, clip, duration)
        markOut = end
        if let start = markIn, start >= end { markIn = nil }
    }

    private func endOfFrame(_ time: Double, _ clip: Clip, _ duration: Double) -> Double {
        min(duration, Timecode.visibleFrame(time, frameSeconds: clip.frameSeconds, duration: duration) + clip.frameSeconds)
    }

    var canMark: Bool {
        guard let clip = selected else { return false }
        return clip.kind != .photo && clip.playable == true && (clip.duration ?? 0) > 0
    }

    var hasMarks: Bool { markIn != nil || markOut != nil }
    private var hasFullMarks: Bool { markIn != nil && markOut != nil }

    /// Начало и конец отмечены, а Enter не нажат: отрезок не должен пропасть при переходе.
    private func saveFullMarks(of clip: Clip? = nil) {
        guard let clip = clip ?? selected, let start = markIn, let end = markOut, end - start >= clip.frameSeconds * 0.5 else { return }
        addSegment(start, end, to: clip)
        clearMarks()
    }

    @discardableResult private func addSegment(_ start: Double, _ end: Double, to clip: Clip) -> Segment {
        var after = clip
        let segment = stamped(Segment(start: start, end: end), clip)
        after.segments = (after.segments + [segment]).sorted { $0.start < $1.start }
        commit("Добавление отрезка", clip, after)
        return segment
    }

    /// Сохранить отмеченный отрезок. Если нет одной из границ, берём текущее место или начало клипа.
    func saveSegment(at time: Double) {
        guard hasMarks, canMark, let clip = selected, let duration = clip.duration else { return }
        let start = markIn ?? 0
        let end = markOut ?? endOfFrame(time, clip, duration)
        guard end - start >= clip.frameSeconds * 0.5 else {
            notice = Notice(text: "Конец отрезка раньше начала")
            return
        }
        let segment = addSegment(start, end, to: clip)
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
        var after = after
        after.held = nil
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
        // Под панелью таймлайна ничего не меняем: она закрывает клипы.
        guard timelineDraft == nil, var change = undoStack.last, let extras = restore(change.before, from: change.after, change.extras) else { return }
        change.extras = extras
        undoStack.removeLast()
        redoStack.append(change)
        notice = Notice(text: "Отменено: \(change.title.lowercased())")
    }

    func redo() {
        guard timelineDraft == nil, var change = redoStack.last, let extras = restore(change.after, from: change.before, change.extras) else { return }
        change.extras = extras
        redoStack.removeLast()
        undoStack.append(change)
        notice = Notice(text: "Повторено: \(change.title.lowercased())")
    }

    /// Возвращает переехавшие спутники, nil: не вышло.
    private func restore(_ target: Clip, from source: Clip, _ extras: [Archive.Step]) -> [Archive.Step]? {
        guard let archive, let current = clips.first(where: { $0.id == target.id }) else { return nil }
        var result = current, extras = extras
        if target.path != source.path {
            do {
                // Возвращаем ровно туда, где файл лежал, а не на место, вычисленное заново.
                // Файл с тех пор сменил место (переложили в Finder или прежнее было занято): список спутников устарел.
                let moved = current.path == source.path
                    ? try archive.restore(current.path, to: target.path, extras: extras.map(\.reversed))
                    : try move(current, to: target.path, target.status, in: archive)
                result.path = moved.path
                extras = moved.extras
            } catch {
                errorMessage = error.localizedDescription
                return nil
            }
            result.status = target.status
            result.folder = target.folder
            result.held = target.status == .new && !target.segments.isEmpty ? true : nil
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
        lastPlaced = nil
        // Отмена сама ничего не решает: клип, с которого она уводит, остаётся как есть.
        isRestoring = true
        defer { isRestoring = false }
        search = ""
        filter = result.status
        selectedID = result.id
        clearMarks()
        return extras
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
            try archive.save(clips, folders: folders, timelineFrame: timelineFrame)
            remember()
        } catch {
            errorMessage = "Разметка не сохранилась: \(error.localizedDescription)"
        }
    }

    /// Закончить с архивом: забрать размеченный клип и дописать манифест.
    func close() {
        leave(selectedID)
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
                let pending = clips.filter(shouldProbe)
                guard !pending.isEmpty else { return }
                let batch = ([selected].compactMap { $0 }.filter(shouldProbe)
                    + pending.filter { $0.id != selectedID }).prefix(4)
                await withTaskGroup(of: (Clip.ID, String, MediaInfo).self) { group in
                    for clip in batch {
                        group.addTask { (clip.id, clip.path, await MediaProbe.info(archive.url(clip.path), kind: clip.kind)) }
                    }
                    for await (id, path, info) in group {
                        // Если файл успели перенести, результат мог быть ложным: прочитаем ещё раз.
                        guard session == self.session, let i = clips.firstIndex(where: { $0.id == id }), clips[i].path == path else { continue }
                        if clips[i].playable == true, !info.playable { unread.insert(id); continue }
                        clips[i].duration = info.duration
                        clips[i].width = info.width
                        clips[i].height = info.height
                        clips[i].frameDuration = info.frameDuration
                        clips[i].sourceStart = info.sourceStart
                        clips[i].hasAudio = info.hasAudio
                        clips[i].playable = info.playable
                        clips[i].pictureLength = clips[i].kind == .video ? true : nil
                        if clips[i].status == .approved { queueFrames(id) }
                    }
                }
                guard session == self.session else { return }
                if touched, saveTask == nil { saveSoon() }
            }
        }
    }

    private func shouldProbe(_ clip: Clip) -> Bool { clip.needsProbe && !unread.contains(clip.id) }

    private func needsFrames(_ clip: Clip) -> Bool {
        guard clip.status == .approved, clip.playable == true, clip.kind != .audio, !clip.isMissing else { return false }
        return clip.segments.isEmpty ? clip.frames.isEmpty : clip.segments.contains { $0.frames.isEmpty }
    }

    private func queueFrames(_ id: Clip.ID) {
        guard touched else { return }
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

    /// Спросить частоту кадров. Если сохранять нечего, сразу объяснить почему.
    func exportTimeline(_ scope: TimelineScope = .all) {
        guard archive != nil else { return }
        guard let rates = FCPXML.rates(timelineClips(scope)) else { timelineDraft = nil; writeTimeline(scope, frame: nil); return }
        releaseFocus()
        timelineDraft = TimelineDraft(scope: scope, rates: rates, remembered: timelineFrame)
    }

    func saveTimeline() {
        guard let draft = timelineDraft else { return }
        timelineDraft = nil
        if draft.isPicked, draft.frame != timelineFrame {
            timelineFrame = draft.frame
            touched = true
            saveNow()
        }
        writeTimeline(draft.scope, frame: draft.frame)
    }

    private func writeTimeline(_ scope: TimelineScope, frame: Rational?) {
        guard let archive else { return }
        let group: String? = switch scope {
        case .all: nil
        case .loose: "без папки"
        case .folder(let name): name
        }
        let chosen = timelineClips(scope)
        let target = archive.timelineURL(scope)
        let name = archive.root.lastPathComponent + (group.map { ", \($0)" } ?? "")
        let result = FCPXML.make(chosen, root: archive.root, name: name, frame: frame)
        guard result.segmentCount > 0 else {
            errorMessage = result.skipped.isEmpty
                ? "Здесь пока нет одобренных видео, экспортировать нечего."
                : "В таймлайн входят только видео, которые открывает macOS. Не вошло: \(leftOut(result.skipped)). Добавьте их в Resolve вручную."
            return
        }
        do {
            try FileManager.default.createDirectory(at: archive.serviceURL, withIntermediateDirectories: true)
            try Data(result.xml.utf8).write(to: target, options: .atomic)
            showInFinder(target)
            var text = "Таймлайн готов, отрезков: \(result.segmentCount)"
            if !result.skipped.isEmpty { text += ", не вошло: \(leftOut(result.skipped))" }
            notice = Notice(text: text, tone: .approve)
        } catch {
            errorMessage = "Не удалось записать таймлайн: \(error.localizedDescription)"
        }
    }

    /// «фото 2, звук 1, видео 1»
    private func leftOut(_ paths: [String]) -> String {
        let kinds = clips.filter { paths.contains($0.path) }.map(\.kind)
        return [(MediaKind.photo, "фото"), (.audio, "звук"), (.video, "видео")].compactMap { kind, word in
            let n = kinds.count { $0 == kind }
            return n > 0 ? "\(word) \(n)" : nil
        }.joined(separator: ", ")
    }

    /// Порядок в таймлайне тот же, что в «Годных»: по папкам.
    func timelineClips(_ scope: TimelineScope) -> [Clip] {
        ManifestMarkdown.group(clips.filter { $0.status == .approved && !$0.isMissing }, folders).filter {
            switch scope {
            case .all: true
            case .loose: $0.folder == nil
            case .folder(let name): $0.folder == name
            }
        }.flatMap(\.clips)
    }

    func revealSelected() {
        guard let archive else { return }
        NSWorkspace.shared.activateFileViewerSelecting([selected.map { archive.url($0.path) } ?? archive.root])
    }
}
