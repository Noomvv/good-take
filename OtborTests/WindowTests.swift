import SwiftUI
import Testing
@testable import Otbor

/// Окно целиком, но на экран оно не выводится.
@MainActor @Suite(.serialized)
struct WindowTests {
    /// SwiftUI ставит курсор только в активном окне.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    private func window(_ view: some View) -> NSWindow {
        let window = KeyWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = NSHostingView(rootView: view)
        return window
    }

    private func focusedField(_ window: NSWindow) -> String? {
        ((window.firstResponder as? NSTextView)?.delegate as? NSTextField).map { $0.placeholderString ?? $0.placeholderAttributedString?.string ?? "?" }
    }

    private func find(_ prompt: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, (field.placeholderAttributedString?.string ?? field.placeholderString) == prompt { return field }
        return view.subviews.lazy.compactMap { find(prompt, in: $0) }.first
    }

    /// F открывает «Имя папки» с курсором внутри, даже если в этот момент курсор забрала заметка.
    @Test(arguments: [(320, 180), (180, 320)])
    func folderFieldTakesFocus(_ size: (Int, Int)) async throws {
        let t = try TempArchive([:])
        try await TestMovie.write(to: t.archive.url("1.mov"), seconds: 1, fps: 25, width: size.0, height: size.1)
        let defaults = MemoryDefaults()
        let library = Library(defaults: defaults), player = PlayerModel()
        player.player.isMuted = true
        let window = window(ContentView(library: library, player: player, claude: ClaudeSession(), showClaude: .constant(false), searching: .constant(false)).defaultAppStorage(defaults))
        library.open(t.archive.root)
        library.start()
        let note = "Что в кадре, для чего подойдёт"
        func field(_ prompt: String) -> NSTextField? { find(prompt, in: window.contentView!) }
        for _ in 0..<300 where library.selected?.playable != true || field(note) == nil { try await Task.sleep(for: .milliseconds(20)) }

        for isStolen in [false, true] {
            _ = KeyRouter.perform(3, [], library, player)
            for _ in 0..<100 where focusedField(window) != "Имя папки" { try await Task.sleep(for: .milliseconds(5)) }
            if isStolen { window.makeFirstResponder(field(note)) }
            try await Task.sleep(for: .milliseconds(300))
            #expect(focusedField(window) == "Имя папки" && library.folderFieldActive)
            library.folderQuery = nil
            try await Task.sleep(for: .milliseconds(100))
            #expect(focusedField(window) == nil && !library.folderFieldActive)
        }

        // Набранное попадает в имя папки, Enter кладёт клип, заметка остаётся пустой.
        _ = KeyRouter.perform(3, [], library, player)
        try await Task.sleep(for: .milliseconds(300))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("Закат", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(library.folderQuery == "Закат")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(t.exists("Одобрено/Закат/1.mov") && library.clips.allSatisfy { $0.note.isEmpty })
    }

    private func key(_ code: UInt16, _ text: String, isRepeat: Bool = false, _ window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                         characters: text, charactersIgnoringModifiers: text, isARepeat: isRepeat, keyCode: code)!
    }

    /// Сразу после F буквы X и цифры попадают в имя папки, а не отправляют клип в брак или в папку.
    @Test func typingRightAfterFGoesToFolderName() async throws {
        let t = try TempArchive(["1.mov": "1", "2.mov": "22"])
        let defaults = MemoryDefaults()
        let library = Library(defaults: defaults), player = PlayerModel()
        let window = window(ContentView(library: library, player: player, claude: ClaudeSession(), showClaude: .constant(false), searching: .constant(false)).defaultAppStorage(defaults))
        library.open(t.archive.root)
        library.start()
        try await Task.sleep(for: .milliseconds(500))
        library.addFolder("Лес")
        /// Как в программе: сначала маршрут клавиш, потом само окно.
        func send(_ code: UInt16, _ text: String, isRepeat: Bool = false) {
            let event = key(code, text, isRepeat: isRepeat, window)
            if KeyRouter.handle(event, in: window, library, player) { return }
            if let editor = window.firstResponder as? NSTextView { editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        }
        // Поля ещё нет на экране.
        send(3, "а")
        send(3, "а", isRepeat: true)
        send(7, "Ч")
        send(18, "1")
        #expect(library.folderQuery == "Ч1" && t.exists("1.mov"))
        // Поле появилось и не стёрло набранное.
        try await Task.sleep(for: .milliseconds(20))
        send(7, "ч")
        try await Task.sleep(for: .milliseconds(300))
        send(7, "ч")
        #expect(library.folderQuery == "Ч1чч" && focusedField(window) == "Имя папки")
        // Курсор ушёл щелчком по кадру, а поле осталось открытым.
        window.makeFirstResponder(nil)
        send(7, "ч")
        #expect(library.folderQuery == "Ч1ччч" && t.exists("1.mov") && library.clips.allSatisfy { $0.status == .new })
        window.makeFirstResponder(nil)
        send(53, "\u{1b}")
        #expect(library.folderQuery == nil)
        try await Task.sleep(for: .milliseconds(100))
        send(7, "ч")
        #expect(t.exists("Удалить/1.mov"))
    }

    /// Пока выбирают частоту таймлайна, клавиши меняют только её, а клипы остаются на месте.
    @Test func timelinePanelTakesKeys() async throws {
        let t = try TempArchive([:])
        for name in ["1.mov", "2.mov"] { try await TestMovie.write(to: t.archive.url(name), seconds: 1, fps: 25) }
        let defaults = MemoryDefaults()
        let library = Library(defaults: defaults), player = PlayerModel()
        player.player.isMuted = true
        library.showInFinder = { _ in }
        let window = window(ContentView(library: library, player: player, claude: ClaudeSession(), showClaude: .constant(false), searching: .constant(false)).defaultAppStorage(defaults))
        library.open(t.archive.root)
        library.start()
        for _ in 0..<300 where library.clips.count != 2 || library.clips.contains(where: { $0.playable == nil }) { try await Task.sleep(for: .milliseconds(20)) }
        library.approve()
        library.exportTimeline()
        try await Task.sleep(for: .milliseconds(300))
        func send(_ code: UInt16, _ text: String = "") { #expect(KeyRouter.handle(key(code, text, window), in: window, library, player)) }
        let selected = library.selectedID
        send(7, "ч")
        send(18, "1")
        send(124)
        #expect(t.exists("2.mov") && library.selectedID == selected && library.timelineDraft?.frame == Rational(1001, 30000))
        for _ in 0..<9 { send(123) }
        #expect(library.timelineDraft?.frame == Rational(1001, 24000))
        send(53)
        #expect(library.timelineDraft == nil && !t.exists("_Отбор/Одобренное.fcpxml"))
        library.exportTimeline()
        send(36)
        #expect(library.timelineDraft == nil && t.exists("_Отбор/Одобренное.fcpxml") && t.exists("2.mov"))
        send(7, "ч")
        #expect(t.exists("Удалить/2.mov"))
    }

    /// То же для поиска. После Enter клавиши снова управляют просмотром, повторный ⌘F возвращает курсор.
    @Test func typingRightAfterSearchGoesToSearch() async throws {
        let t = try TempArchive(["1.mov": "1", "2.mov": "22"])
        let defaults = MemoryDefaults()
        let library = Library(defaults: defaults), player = PlayerModel()
        let state = SearchState()
        let window = window(SearchHost(state: state, library: library, player: player).defaultAppStorage(defaults))
        library.open(t.archive.root)
        library.start()
        try await Task.sleep(for: .milliseconds(500))
        library.openSearch(&state.isOpen)
        #expect(KeyRouter.handle(key(7, "ч", window), in: window, library, player))
        #expect(library.search == "ч" && t.exists("1.mov") && t.exists("2.mov"))
        library.search = "mov"
        try await Task.sleep(for: .milliseconds(300))
        #expect(focusedField(window) == "Имя, папка или заметка")
        window.makeFirstResponder(nil)
        library.openSearch(&state.isOpen)
        #expect(focusedField(window) == "Имя, папка или заметка")
        #expect((window.firstResponder as? NSTextView)?.selectedRange().length == 3)
        window.makeFirstResponder(nil)
        #expect(KeyRouter.handle(key(7, "ч", window), in: window, library, player))
        #expect(t.exists("Удалить/1.mov") && library.search == "mov")
    }

    @Observable final class SearchState { var isOpen = false }
    private struct SearchHost: View {
        @Bindable var state: SearchState
        var library: Library
        var player: PlayerModel
        var body: some View { ContentView(library: library, player: player, claude: ClaudeSession(), showClaude: .constant(false), searching: $state.isOpen) }
    }

    @Test func searchTakesFocus() async throws {
        let t = try TempArchive(["1.mov": "1"])
        let defaults = MemoryDefaults()
        let library = Library(defaults: defaults)
        let window = window(ContentView(library: library, player: PlayerModel(), claude: ClaudeSession(), showClaude: .constant(false), searching: .constant(true)).defaultAppStorage(defaults))
        library.open(t.archive.root)
        library.start()
        try await Task.sleep(for: .milliseconds(600))
        #expect(focusedField(window) == "Имя, папка или заметка")
    }

    /// Новый заголовок окна возвращал кнопки в угол, пока окно не становилось активным.
    @Test func windowButtonsStayInPanel() async throws {
        let window = window(Color.black.background(WindowChrome()))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let kinds = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
        func places() -> [CGRect] { kinds.compactMap { window.standardWindowButton($0) }.map { $0.convert($0.bounds, to: nil) } }
        let wanted = places()
        #expect(wanted.map(\.minX) == [30, 52, 74])
        for title in ["Тест Good Take", "Архив"] {
            window.title = title
            window.layoutIfNeeded()
            // Правка не должна вызывать новую расстановку по кругу.
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(30))
                #expect(places() == wanted)
                window.layoutIfNeeded()
            }
        }
        window.setContentSize(CGSize(width: 1300, height: 800))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        #expect(places().map(\.minX) == [30, 52, 74] && places()[0].midY == 800 - 28 - 7)
    }

    /// macOS сорвала переход в полный экран: кнопки всё равно остаются в панели.
    @Test func failedFullScreenKeepsButtons() async throws {
        let window = window(Color.black.background(WindowChrome()))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        window.title = "Архив"
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(2200))
        #expect(window.standardWindowButton(.closeButton)?.frame.minX == 30)
        window.title = "Другой"
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        #expect(window.standardWindowButton(.closeButton)?.frame.minX == 30)
    }
}
