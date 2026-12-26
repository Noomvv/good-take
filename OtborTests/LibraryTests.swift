import AVFoundation
import Testing
@testable import Otbor

@MainActor @Suite(.serialized)
struct LibraryTests {
    private func open(_ t: TempArchive) async throws -> Library {
        let library = Library(defaults: MemoryDefaults())
        library.open(t.archive.root)
        try await wait { !library.isScanning && library.clips.allSatisfy { $0.playable != nil } }
        library.start()
        return library
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("не дождались")
    }

    @Test func openingWritesNothing() async throws {
        let t = try TempArchive(["a.mov": "1"])
        _ = try await open(t)
        #expect(!t.exists("_Отбор") && !t.exists("Одобрено"))
    }

    @Test func approveRejectUndoRedo() async throws {
        let t = try TempArchive(["a.mov": "1", "b.mov": "22", "c.mov": "333"])
        let library = try await open(t)
        #expect(library.selected?.name == "a.mov")
        library.approve()
        #expect(t.exists("Одобрено/a.mov") && library.selected?.name == "b.mov")
        library.reject()
        #expect(t.exists("Удалить/b.mov") && library.selected?.name == "c.mov")
        #expect(try t.archive.load().clips.map(\.path) == ["Одобрено/a.mov", "Удалить/b.mov", "c.mov"])

        library.undo()
        #expect(t.exists("b.mov") && library.selected?.name == "b.mov")
        library.undo()
        #expect(t.exists("a.mov") && !t.exists("Одобрено/a.mov") && library.selected?.name == "a.mov")
        #expect(library.undoTitle == nil)
        library.redo()
        #expect(t.exists("Одобрено/a.mov") && library.filter == .approved)
        library.returnToNew()
        #expect(t.exists("a.mov"))
    }

    @Test func realVideoSegmentsFramesAndUndo() async throws {
        // Ролик делает сам тест, чтобы не хранить видео в репозитории.
        let t = try TempArchive([:])
        try await TestMovie.write(to: t.archive.url("clip.mov"), seconds: 4, fps: 25)
        let library = try await open(t)
        let clip = try #require(library.selected)
        #expect(clip.playable == true && clip.width == 320 && clip.frameDuration == Rational(1, 25))
        #expect(abs((clip.duration ?? 0) - 4) < 0.05)

        library.setIn(1)
        library.setOut(1.96)
        library.saveSegment(at: 0)
        library.setIn(3)
        library.saveSegment(at: 3.48)
        #expect(library.selected?.segments.map(\.startTimecode) == ["00:00:01:00", "00:00:03:00"])
        #expect(library.selected?.segments.map(\.endTimecode) == ["00:00:02:00", "00:00:03:13"])
        #expect(library.selected?.isDraft == true)

        let segment = try #require(library.selected?.segments.first)
        library.setNote("важно", segment: segment.id, clip: clip.id)
        library.approve()
        try await wait { library.framesInWork == 0 }
        let approved = try #require(library.clips.first)
        #expect(approved.segments.allSatisfy { $0.frames.count == 3 })
        #expect(approved.segments.flatMap(\.frames).allSatisfy { t.exists($0) })

        library.undo()
        try await wait { library.framesInWork == 0 }
        #expect(t.exists("clip.mov"))
        #expect(!approved.segments.flatMap(\.frames).contains { t.exists($0) })
        library.undo()
        #expect(library.selected?.segments.count == 1 && library.selected?.segments.first?.note == "важно")
    }

    @Test func keyboardSorting() async throws {
        let t = try TempArchive([:])
        try await TestMovie.write(to: t.archive.url("1.mov"), seconds: 2, fps: 25)
        for name in ["2.mov", "3.mov"] { try FileManager.default.copyItem(at: t.archive.url("1.mov"), to: t.archive.url(name)) }
        let library = try await open(t)
        let player = PlayerModel()
        func press(_ code: UInt16, isRepeat: Bool = false) { _ = KeyRouter.perform(code, [], isRepeat: isRepeat, library, player) }

        player.load(t.archive.url("1.mov"), autoplay: false)
        press(34)
        player.seek(0.96)
        press(31)
        press(36)
        #expect(library.selected?.segments.map(\.end) == [1.0] && library.selected?.name == "1.mov")
        press(36, isRepeat: true)
        #expect(library.selected?.status == .new)
        press(36)
        #expect(t.exists("Одобрено/1.mov") && library.selected?.name == "2.mov")
        press(7)
        press(7, isRepeat: true)
        #expect(t.exists("Удалить/2.mov") && t.exists("3.mov"))
        #expect(!KeyRouter.perform(6, .command, library, player))
        try await wait { library.framesInWork == 0 }
    }

    private func press(_ code: UInt16, _ library: Library, _ player: PlayerModel) { _ = KeyRouter.perform(code, [], library, player) }

    private func movies(_ names: [String]) async throws -> TempArchive {
        let t = try TempArchive([:])
        try await TestMovie.write(to: t.archive.url("m.mov"), seconds: 2, fps: 25)
        for name in names {
            let url = t.archive.url(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: t.archive.url("m.mov"), to: url)
        }
        try FileManager.default.removeItem(at: t.archive.url("m.mov"))
        return t
    }

    private func mark(_ library: Library) { library.setIn(0.2); library.setOut(1); library.saveSegment(at: 1) }

    @Test func foldersByDigitAndExactUndo() async throws {
        let t = try TempArchive(["д/a.mov": "1", "е/a.mov": "22", "я/z.mov": "333"])
        let library = try await open(t)
        let player = PlayerModel()
        #expect(library.addFolder("Закат") == "Закат" && library.addFolder("закат") == "Закат")
        library.addFolder("Дрон")
        #expect(library.folders == ["Закат", "Дрон"])
        press(18, library, player)
        press(18, library, player)
        #expect(t.read("Одобрено/Закат/a.mov") == "1" && t.read("Одобрено/Закат/a (2).mov") == "22")
        #expect(library.count(inFolder: "Закат") == 2)

        // Второй из тёзок уходит в другую папку и возвращается под прежним именем.
        library.filter = .approved
        library.selectedID = library.clips.first { $0.originalPath == "е/a.mov" }?.id
        press(19, library, player)
        #expect(t.read("Одобрено/Дрон/a.mov") == "22")
        library.undo()
        #expect(t.read("Одобрено/Закат/a (2).mov") == "22" && library.selected?.folder == "Закат")
        library.undo()
        #expect(t.read("е/a.mov") == "22" && library.selected?.status == .new)
        library.redo()
        library.redo()
        #expect(t.read("Одобрено/Дрон/a.mov") == "22" && library.selected?.folder == "Дрон")
        press(23, library, player)
        #expect(library.notice?.text.contains("цифрой 5") == true)

        let again = try await open(t)
        #expect(again.folders == ["Закат", "Дрон"] && again.count(inFolder: "Закат") == 1 && again.count(.new) == 1)
        library.removeFolder("Дрон")
        #expect(library.folders.count == 2)
    }

    @Test func leavingMarkedClipApprovesIt() async throws {
        let t = try await movies(["1.mov", "2.mov", "3.mov", "4.mov"])
        let library = try await open(t)
        library.selectNeighbour(1)
        #expect(t.exists("1.mov") && library.selected?.name == "2.mov")
        mark(library)
        library.selectNeighbour(1)
        #expect(t.exists("Одобрено/2.mov") && library.selected?.name == "3.mov")

        // После отмены сам не переезжает, пока отрезки не тронут.
        library.undo()
        #expect(t.exists("2.mov") && library.selected?.segments.count == 1)
        library.selectNeighbour(1)
        #expect(t.exists("2.mov") && library.selected?.name == "3.mov")
        library.selectNeighbour(-1)
        mark(library)
        library.filter = .approved
        #expect(t.exists("Одобрено/2.mov"))

        // Начало и конец без Enter тоже не пропадают.
        library.filter = .new
        library.selectedID = library.clips.first { $0.name == "4.mov" }?.id
        library.setIn(0.4)
        library.setOut(1)
        library.selectNeighbour(1)
        #expect(t.exists("Одобрено/4.mov") && library.selected?.name == "3.mov")
        mark(library)
        library.close()
        #expect(t.exists("Одобрено/3.mov") && t.exists("1.mov"))
        #expect(try t.archive.load().clips.count { $0.status == .approved } == 3)
        try await wait { library.framesInWork == 0 }
    }

    @Test func rejectBeatsSegments() async throws {
        let t = try await movies(["1.mov", "2.mov"])
        let library = try await open(t)
        mark(library)
        library.reject()
        #expect(t.exists("Удалить/1.mov") && !t.exists("Одобрено") && library.selected?.name == "2.mov")
        library.undo()
        #expect(library.selected?.segments.count == 1 && library.selected?.held == true)
        library.open(t.archive.root)
        #expect(t.exists("1.mov"))
        try await wait { library.framesInWork == 0 && !library.isScanning }
    }

    @Test func searchAndCreateFolder() async throws {
        let t = try TempArchive(["1.mov": "1", "2.mov": "22", "3.mov": "333", "4.mov": "4444"])
        let library = try await open(t)
        let player = PlayerModel()
        press(3, library, player)
        #expect(library.folderQuery == "" && library.folderOptions.isEmpty)
        library.folderQuery = "a/b"
        #expect(library.folderProblem != nil && library.folderOptions.isEmpty)
        library.folderQuery = "Закат"
        #expect(library.folderOptions == [.create("Закат")])
        press(36, library, player)
        #expect(t.exists("Одобрено/Закат/1.mov") && library.folderQuery == nil && library.digit(of: "Закат") == 1)

        library.folderQuery = "зак"
        #expect(library.folderOptions == [.existing("Закат"), .create("зак")])
        library.moveFolderChoice(1)
        library.moveFolderChoice(1)
        library.choose()
        #expect(t.exists("Одобрено/зак/2.mov") && library.folders == ["Закат", "зак"])
        library.folderQuery = "ЗАКАТ"
        #expect(library.folderOptions == [.existing("Закат")])
        press(53, library, player)
        #expect(library.folderQuery == nil && library.selected?.name == "3.mov")

        library.approve()
        #expect(library.timelineClips(.all).map(\.name) == ["1.mov", "2.mov", "3.mov"])
        #expect(library.timelineClips(.loose).map(\.name) == ["3.mov"])
        #expect(library.timelineClips(.folder("зак")).map(\.name) == ["2.mov"])

        #expect(!library.blackBackground)
        press(11, library, player)
        #expect(library.blackBackground)
    }

    @Test func structureScreenAndRecents() async throws {
        let t = try TempArchive(["а/1.mov": "1", "а/б/2.mov": "22", "3.mov": "333"])
        let defaults = MemoryDefaults()
        let library = Library(defaults: defaults), player = PlayerModel()
        library.open(t.archive.root)
        try await wait { !library.isScanning }
        press(7, library, player)
        // То же из меню: до начала отбора решения не принимаются.
        library.reject(); library.approve(); library.returnToNew()
        #expect(!library.isStarted && t.exists("3.mov") && library.recent.first?.summary == "новая папка, 3 клипа")
        press(36, library, player)
        #expect(library.isStarted && library.count(.new) == 3)
        library.reject()
        #expect(library.tree.map(\.name) == ["Вне папок", "а"] && library.tree[1].left == 2 && library.tree[1].children.map(\.id) == ["а/б"])
        #expect(library.tree[0].rejected == 1 && library.tree[0].left == 0)
        library.filter = .rejected
        #expect(library.tree.map(\.name) == ["Вне папок"])

        let again = Library(defaults: defaults)
        #expect(again.recent.first?.summary == "осталось 2 из 3")
        #expect(RecentArchive(path: "/Volumes/НетТакогоДиска/Море").summary == "диск НетТакогоДиска не подключён")
        again.open(t.archive.root)
        #expect(again.isStarted)
        try await wait { !again.isScanning }
    }

    private func select(_ name: String, _ library: Library) {
        library.selectedID = library.clips.first { $0.name == name }?.id
    }

    @Test func sharedSidecarFollowsApprovedTwin() async throws {
        let t = try TempArchive(["IMG_1.HEIC": "h", "IMG_1.MOV": "vv", "IMG_1.AAE": "a", "z.mov": "zzz"])
        let library = try await open(t)
        library.addFolder("Закат")
        select("IMG_1.HEIC", library)
        library.place(in: "Закат")
        select("IMG_1.MOV", library)
        library.reject()
        #expect(t.exists("Удалить/IMG_1.MOV") && !t.exists("Удалить/IMG_1.AAE") && t.exists("Одобрено/Закат/IMG_1.AAE"))
        library.undo()
        #expect(t.exists("IMG_1.MOV") && t.exists("IMG_1.AAE"))
        library.redo()
        #expect(t.exists("Одобрено/Закат/IMG_1.AAE") && t.exists("Удалить/IMG_1.MOV"))
        library.undo()
        library.undo()
        #expect(["IMG_1.HEIC", "IMG_1.MOV", "IMG_1.AAE"].allSatisfy { t.exists($0) })
        // Оба в браке: спутник тоже.
        select("IMG_1.HEIC", library)
        library.reject()
        #expect(t.exists("IMG_1.AAE"))
        select("IMG_1.MOV", library)
        library.reject()
        #expect(t.exists("Удалить/IMG_1.AAE"))
    }

    @Test func undoReturnsSidecarToItsOwner() async throws {
        let t = try TempArchive(["A/D1.JPG": "j", "B/D1.MP4": "vv", "B/D1.SRT": "титры", "z.mov": "zzz"])
        let library = try await open(t)
        library.addFolder("Закат")
        select("D1.JPG", library)
        library.place(in: "Закат")
        select("D1.MP4", library)
        library.place(in: "Закат")
        #expect(t.exists("Одобрено/Закат/D1.JPG") && t.exists("Одобрено/Закат/D1 (2).MP4") && t.exists("Одобрено/Закат/D1 (2).SRT"))
        library.undo()
        library.undo()
        #expect(t.exists("A/D1.JPG") && t.exists("B/D1.MP4") && t.read("B/D1.SRT") == "титры" && !t.exists("A/D1.SRT"))
        library.redo()
        library.redo()
        #expect(t.exists("Одобрено/Закат/D1 (2).SRT") && !t.exists("B/D1.SRT"))
    }

    @Test func returnToNewWithMarksStaysNew() async throws {
        let t = try await movies(["1.mov", "2.mov"])
        let library = try await open(t)
        library.approve()
        library.approve()
        library.filter = .approved
        select("1.mov", library)
        library.setIn(0.4)
        library.setOut(1)
        library.returnToNew()
        #expect(t.exists("1.mov") && library.selected?.name == "2.mov")
        #expect(library.clips.first { $0.name == "1.mov" }?.segments.count == 1)

        // У одобренного отметки не пропадают при переходе.
        library.filter = .new
        library.approve()
        library.filter = .approved
        select("1.mov", library)
        library.setIn(1.2)
        library.setOut(1.6)
        library.selectNeighbour(1)
        #expect(library.selected?.name == "2.mov" && t.exists("Одобрено/1.mov"))
        #expect(library.clips.first { $0.name == "1.mov" }?.segments.count == 2)
        try await wait { library.framesInWork == 0 }
    }

    @Test func marksTakeVisibleFrame() async throws {
        let t = try await movies(["1.mov"])
        let library = try await open(t)
        // Между кадрами на экране остаётся предыдущий.
        library.setIn(0.43)
        library.setOut(1.03)
        library.saveSegment(at: 0)
        #expect(library.selected?.segments.map(\.startTimecode) == ["00:00:00:10"])
        #expect(library.selected?.segments.map(\.endTimecode) == ["00:00:01:01"])
        let player = PlayerModel()
        player.load(t.archive.url("1.mov"), autoplay: false)
        player.seek(1.03)
        player.step(1, frameSeconds: 0.04, duration: 2)
        #expect(abs(player.time - 1.04) < 1e-6)
    }

    @Test func browsingWritesNoFramesUntilDecision() async throws {
        let t = try await movies(["Одобрено/1.mov", "2.mov"])
        for _ in 0..<2 {
            let library = try await open(t)
            try await wait { library.framesInWork == 0 }
            #expect(!t.exists("_Отбор"))
        }
        let library = try await open(t)
        library.reject()
        try await wait { library.framesInWork == 0 }
        library.close()
        #expect(library.clips.first { $0.name == "1.mov" }?.frames.isEmpty == false)
        let again = try await open(t)
        try await wait { again.framesInWork == 0 }
        #expect(try FileManager.default.contentsOfDirectory(atPath: t.archive.url("_Отбор/кадры").path).count == 1)
    }

    @Test func sharedSidecarLeavesRejectedWithItsClip() async throws {
        let t = try TempArchive(["I.HEIC": "h", "I.MOV": "vv", "I.AAE": "a", "z.mov": "zzz"])
        let library = try await open(t)
        for name in ["I.HEIC", "I.MOV"] { select(name, library); library.reject() }
        #expect(t.exists("Удалить/I.AAE"))

        library.filter = .rejected
        select("I.HEIC", library)
        library.approve()
        #expect(t.exists("Одобрено/I.HEIC") && t.exists("Одобрено/I.AAE") && t.exists("Удалить/I.MOV") && !t.exists("Удалить/I.AAE"))
        library.undo()
        #expect(t.exists("Удалить/I.HEIC") && t.exists("Удалить/I.AAE"))

        select("I.HEIC", library)
        library.returnToNew()
        #expect(t.exists("I.HEIC") && t.exists("I.AAE") && t.exists("Удалить/I.MOV"))
        // Пара возвращается следом и садится рядом под своим именем.
        library.filter = .rejected
        select("I.MOV", library)
        library.returnToNew()
        #expect(t.exists("I.MOV") && t.exists("I.AAE"))
    }

    @Test func redoAfterTakenPlaceKeepsSidecarWithApproved() async throws {
        let t = try TempArchive(["I.HEIC": "h", "I.MOV": "vv", "I.AAE": "a", "z.mov": "zzz"])
        let library = try await open(t)
        select("I.HEIC", library)
        library.approve()
        select("I.MOV", library)
        library.reject()
        #expect(t.exists("Одобрено/I.AAE"))
        try t.write("I.MOV", "другой файл")
        library.undo()
        #expect(t.read("I (2).MOV") == "vv" && t.exists("I (2).AAE") && t.read("I.MOV") == "другой файл")
        library.redo()
        #expect(t.read("Удалить/I.MOV") == "vv" && t.exists("Одобрено/I.AAE") && !t.exists("Удалить/I.AAE"))
        #expect(t.read("I.MOV") == "другой файл")
    }

    @Test func sharedSidecarGoesToNewTwinWhenOtherIsRejected() async throws {
        let t = try TempArchive(["I.HEIC": "h", "I.MOV": "vv", "I.AAE": "a", "z.mov": "zzz"])
        let library = try await open(t)
        for name in ["I.HEIC", "I.MOV"] { select(name, library); library.approve() }
        select("I.MOV", library)
        library.returnToNew()
        #expect(t.exists("I.MOV") && t.exists("Одобрено/I.AAE"))
        select("I.HEIC", library)
        library.reject()
        #expect(t.exists("Удалить/I.HEIC") && t.exists("I.AAE") && !t.exists("Удалить/I.AAE"))
        library.undo()
        #expect(t.exists("Одобрено/I.HEIC") && t.exists("Одобрено/I.AAE"))
        library.redo()
        select("I.MOV", library)
        library.approve()
        #expect(t.exists("Одобрено/I.MOV") && t.exists("Одобрено/I.AAE"))
    }

    /// Любая цепочка решений: общий спутник всегда рядом с хозяином и не в браке, пока есть не отбракованный.
    /// Отмена и повтор проходят ровно через те же состояния.
    @Test func sidecarInvariantOnRandomDecisions() async throws {
        let owners = ["I.HEIC", "I.MOV", "I.JPG"]
        let t = try TempArchive(["д/I.HEIC": "h", "д/I.MOV": "vv", "д/I.JPG": "jjj", "д/I.AAE": "a", "z.mov": "zzzz"])
        let library = try await open(t)
        library.addFolder("Закат")
        func files() throws -> [String] {
            try FileManager.default.subpathsOfDirectory(atPath: t.archive.root.path)
                .filter { !$0.hasPrefix("_Отбор") && !($0 as NSString).pathExtension.isEmpty }.sorted()
        }
        func stem(_ path: String) -> String { (path as NSString).deletingPathExtension }
        var seed: UInt64 = 7
        func random(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(n))
        }
        for round in 0..<12 {
            var states = [try files()], log: [String] = []
            for _ in 0..<50 {
                let name = owners[random(3)], action = random(4)
                select(name, library)
                switch action {
                case 0: library.approve()
                case 1: library.place(in: "Закат")
                case 2: library.reject()
                default: library.returnToNew()
                }
                log.append("\(name):\(action)")
                let now = try files()
                if now != states.last { states.append(now) }
                let clips = library.clips.filter { owners.contains($0.name) }
                let sidecars = now.filter { $0.hasSuffix(".AAE") }
                let place = try #require(sidecars.first)
                let isFine = clips.count == 3 && sidecars.count == 1 && clips.contains { stem($0.path) == stem(place) }
                    && (!place.hasPrefix("Удалить/") || clips.allSatisfy { $0.status == .rejected })
                #expect(isFine, "\(round) \(log) \(now)")
                if !isFine { return }
            }
            for state in states.dropLast().reversed() { library.undo(); #expect(try files() == state, "отмена \(round) \(log)") }
            #expect(library.undoTitle == nil)
            for state in states.dropFirst() { library.redo(); #expect(try files() == state, "повтор \(round) \(log)") }
            while library.undoTitle != nil { library.undo() }
        }
    }

    /// Частоту выбирают перед сохранением, она запоминается для этого архива. Отмена и частота по умолчанию ничего не запоминают.
    @Test func timelineRateIsRememberedPerArchive() async throws {
        let t = try TempArchive([:]), other = try TempArchive([:])
        for archive in [t.archive, other.archive] { try await TestMovie.write(to: archive.url("a.mov"), seconds: 2, fps: 25) }
        let file = "_Отбор/Одобренное.fcpxml"
        func xml() throws -> String { try String(contentsOf: t.archive.url(file), encoding: .utf8) }
        let library = try await open(t)
        var shown = 0
        library.showInFinder = { _ in shown += 1 }

        library.exportTimeline()
        #expect(library.timelineDraft == nil && library.errorMessage != nil)
        library.errorMessage = nil
        library.approve()

        library.exportTimeline()
        #expect(library.timelineDraft?.frame == Rational(1, 25) && !t.exists(file))
        library.saveTimeline()
        #expect(library.timelineDraft == nil && shown == 1)
        #expect(try xml().contains("duration=\"2s\" tcStart") && t.archive.load().timelineFrame == nil)

        library.exportTimeline()
        library.timelineDraft?.pick(Rational(1, 50))
        library.timelineDraft = nil
        #expect(try t.archive.load().timelineFrame == nil && shown == 1)

        library.exportTimeline()
        library.timelineDraft?.pick(Rational(1001, 30000))
        library.saveTimeline()
        #expect(try xml().contains("frameDuration=\"1001/30000s\"") && t.archive.load().timelineFrame == Rational(1001, 30000))

        // Другой архив про этот выбор не знает, а этот помнит и после нового открытия.
        library.open(other.archive.root)
        try await wait { !library.isScanning && library.clips.allSatisfy { $0.playable != nil } }
        library.start()
        library.approve()
        library.exportTimeline()
        #expect(library.timelineDraft?.frame == Rational(1, 25))
        let again = try await open(t)
        #expect(again.timelineDraft == nil)
        again.exportTimeline()
        #expect(again.timelineDraft?.frame == Rational(1001, 30000) && again.timelineDraft?.rates.usual == Rational(1, 25))
    }

    /// В «Одобрено» клипы уже лежали, решений не было: частота всё равно запоминается. 59,94 есть в списке, даже если таких клипов меньшинство.
    @Test func timelineRateIsRememberedWithoutDecisions() async throws {
        let t = try TempArchive([:])
        try FileManager.default.createDirectory(at: t.archive.url("Одобрено"), withIntermediateDirectories: true)
        try await TestMovie.write(to: t.archive.url("Одобрено/a.mov"), seconds: 1, fps: 25)
        let library = try await open(t)
        library.showInFinder = { _ in }
        library.exportTimeline()
        #expect(library.timelineDraft?.options.contains(Rational(1001, 60000)) == true)
        library.timelineDraft?.pick(Rational(1, 50))
        library.saveTimeline()
        #expect(try t.archive.load().timelineFrame == Rational(1, 50))
        let again = try await open(t)
        again.exportTimeline()
        #expect(again.timelineDraft?.frame == Rational(1, 50))
    }

    /// Пока открыта панель таймлайна, ⌘Z не трогает решения под ней.
    @Test func undoWaitsForTimelinePanel() async throws {
        let t = try TempArchive([:])
        try await TestMovie.write(to: t.archive.url("a.mov"), seconds: 1, fps: 25)
        let library = try await open(t)
        library.approve()
        library.exportTimeline()
        library.undo()
        #expect(t.exists("Одобрено/a.mov") && library.timelineDraft?.rates.pieces == 1)
        library.timelineDraft = nil
        library.undo()
        #expect(t.exists("a.mov") && library.count(.approved) == 0)
        library.filter = .approved
        library.redo()
        library.exportTimeline()
        #expect(library.timelineDraft != nil)
    }

    /// Звук длиннее картинки: клип и кусок на таймлайне кончаются вместе с картинкой.
    @Test func soundLongerThanPicture() async throws {
        let t = try TempArchive([:])
        try await TestMovie.write(to: t.archive.url("a.mov"), seconds: 2, fps: 25, sound: 2.12)
        let whole = try await AVURLAsset(url: t.archive.url("a.mov")).load(.duration).seconds
        #expect(abs(whole - 2.12) < 0.01)
        let library = try await open(t)
        #expect(library.selected?.hasAudio == true && abs((library.selected?.duration ?? 0) - 2) < 0.001)
        library.setIn(1)
        library.setOut(2.1)
        library.saveSegment(at: 2.1)
        #expect((library.clips[0].segments.first?.end ?? 9) <= 2.001)
        if let id = library.clips[0].segments.first?.id { library.deleteSegment(id) }
        #expect(library.clips[0].segments.isEmpty)
        library.approve()
        let xml = FCPXML.make(library.timelineClips(.all), root: t.archive.root, name: "T").xml
        #expect(xml.contains("start=\"0s\" duration=\"2s\" tcFormat"))
    }

    /// Разметка старой версии: длина вместе с хвостом звука. Она исправляется сама, решения и отрезки остаются.
    @Test func oldLengthIsReadAgain() async throws {
        let t = try TempArchive([:])
        try await TestMovie.write(to: t.archive.url("a.mov"), seconds: 2, fps: 25, sound: 2.12)
        let library = try await open(t)
        library.setIn(1)
        library.setOut(1.8)
        library.saveSegment(at: 1.8)
        library.approve()
        library.close()

        var old = try t.archive.load().clips
        #expect(old[0].pictureLength == true)
        old[0].duration = 2.12
        old[0].pictureLength = nil
        old[0].note = "закат"
        old[0].segments[0].end = 2.12
        try t.archive.save(old)

        let again = try await open(t)
        try await wait { again.clips.allSatisfy { !$0.needsProbe } }
        let clip = try #require(again.clips.first)
        #expect(abs((clip.duration ?? 0) - 2) < 0.001 && clip.playable == true)
        #expect(clip.status == .approved && clip.note == "закат" && clip.path == old[0].path)
        #expect(clip.segments.map(\.id) == old[0].segments.map(\.id) && clip.segments[0].end == 2.12)
        // Отрезок до конца звука в таймлайне кончается вместе с картинкой.
        #expect(FCPXML.make(again.timelineClips(.all), root: t.archive.root, name: "T").xml.contains("start=\"1s\" duration=\"1s\" tcFormat"))
        try await wait { (try? t.archive.load().clips.first?.pictureLength) == true }
        #expect(abs((try t.archive.load().clips[0].duration ?? 0) - 2) < 0.001)
    }

    /// Диск на миг не отдал файл: клип из старой разметки остаётся годным и дочитывается при следующем открытии.
    @Test func failedReadKeepsOldData() async throws {
        let t = try TempArchive([:])
        for name in ["a.mov", "b.mov"] { try await TestMovie.write(to: t.archive.url(name), seconds: 2, fps: 25, sound: 2.12) }
        let library = try await open(t)
        library.approve()
        library.approve()
        try await wait { library.clips.allSatisfy { !$0.frames.isEmpty } }
        library.close()

        var old = try t.archive.load().clips
        for i in old.indices { old[i].duration = 2.12; old[i].pictureLength = nil }
        try t.archive.save(old)
        let file = t.archive.url(old[0].path).path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)

        let broken = try await open(t)
        try await wait { broken.clips.last?.needsProbe == false }
        try await Task.sleep(for: .milliseconds(300))
        broken.close()
        #expect(broken.clips[0].playable == true && broken.clips[0].duration == 2.12 && broken.clips[0].needsProbe)
        #expect(broken.timelineClips(.all).count == 2 && old[0].frames.allSatisfy { t.exists($0) })

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
        let again = try await open(t)
        try await wait { again.clips.allSatisfy { !$0.needsProbe } }
        #expect(again.clips.allSatisfy { $0.playable == true && abs(($0.duration ?? 0) - 2) < 0.001 })
    }
}
