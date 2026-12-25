import Foundation
import Testing
@testable import Otbor

@MainActor @Suite(.serialized)
struct LibraryTests {
    private func open(_ t: TempArchive) async throws -> Library {
        let library = Library(defaults: UserDefaults(suiteName: "local.otbor.tests.volatile")!)
        defer { UserDefaults.standard.removePersistentDomain(forName: "local.otbor.tests.volatile") }
        library.open(t.archive.root)
        try await wait { !library.isScanning && library.clips.allSatisfy { $0.playable != nil } }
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
}
