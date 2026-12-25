import Foundation
import Testing
@testable import Otbor

@MainActor @Suite(.serialized)
struct LibraryTests {
    private func open(_ t: TempArchive) async throws -> Library {
        let library = Library(defaults: UserDefaults(suiteName: "local.otbor.tests.library")!)
        defer { UserDefaults.standard.removePersistentDomain(forName: "local.otbor.tests.library") }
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
        let suite = "local.otbor.tests.recents"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let library = Library(defaults: defaults), player = PlayerModel()
        library.open(t.archive.root)
        try await wait { !library.isScanning }
        press(7, library, player)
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
}
