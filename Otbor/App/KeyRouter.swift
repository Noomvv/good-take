import AppKit

/// Клавиши просмотрщика. Сравниваем коды клавиш, а не буквы, поэтому раскладка не важна.
@MainActor
final class KeyRouter {
    private var monitor: Any?

    func install(library: Library, player: PlayerModel) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { Self.handle(event, library, player) } ? nil : event
        }
    }

    static func handle(_ event: NSEvent, _ library: Library, _ player: PlayerModel) -> Bool {
        guard let window = event.window, window.isKeyWindow, window.canBecomeMain, window.attachedSheet == nil, !(window is NSPanel) else { return false }
        return handle(event, in: window, library, player)
    }

    static func handle(_ event: NSEvent, in window: NSWindow, _ library: Library, _ player: PlayerModel) -> Bool {
        guard library.archive != nil, library.errorMessage == nil else { return false }
        if library.timelineDraft != nil { return timeline(event.keyCode, event.modifierFlags, isRepeat: event.isARepeat, library) }
        if let handled = type(event, in: window, library) { return handled }
        guard !(window.firstResponder is NSText) || chooseFolder(event, library), !(window.firstResponder is TerminalView)
        else { return false }
        if window.firstResponder is NSText { return true }
        return perform(event.keyCode, event.modifierFlags, isRepeat: event.isARepeat, library, player)
    }

    /// Пока выбирают частоту таймлайна, клавиши просмотрщика молчат. Сочетания с ⌘ и Control идут в меню.
    static func timeline(_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false, _ library: Library) -> Bool {
        guard modifiers.isDisjoint(with: [.command, .control]) else { return false }
        switch keyCode {
        case 123, 124: library.timelineDraft?.move(keyCode == 124 ? 1 : -1)
        case 36, 76: if !isRepeat { library.saveTimeline() }
        case 53: library.timelineDraft = nil
        default: break
        }
        return true
    }

    /// Клавиши открытого поля, в котором нет курсора. nil: такого поля нет, false: курсор поставлен, событие получит само поле.
    static func type(_ event: NSEvent, in window: NSWindow, _ library: Library) -> Bool? {
        guard library.isStarted, event.modifierFlags.isDisjoint(with: [.command, .control]) else { return nil }
        let link: FieldLink
        if library.searchField.isAwaited {
            link = library.searchField
        } else if library.folderQuery != nil, library.folderField.isAwaited || !(window.firstResponder is NSText || window.firstResponder is TerminalView) {
            link = library.folderField
        } else {
            return nil
        }
        if link.isFocused { return nil }
        // Клавишу, которой открыли поле, ещё держат.
        if event.isARepeat { return true }
        let isFolder = link === library.folderField
        if isFolder, [36, 76, 53, 125, 126].contains(event.keyCode) {
            switch event.keyCode {
            case 53: library.folderQuery = nil
            case 125, 126: library.moveFolderChoice(event.keyCode == 125 ? 1 : -1)
            default: library.choose()
            }
            return true
        }
        if link.focus(selectAll: false) { return false }
        // Поле ещё не на экране: набранное дождётся его в тексте.
        let typed = String(String.UnicodeScalarView((event.characters ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }))
        if isFolder { library.folderQuery? += typed } else { library.search += typed }
        return true
    }

    /// В поле «В какую папку» стрелки вверх и вниз выбирают вариант.
    private static func chooseFolder(_ event: NSEvent, _ library: Library) -> Bool {
        guard library.folderFieldActive, library.folderQuery != nil, event.keyCode == 125 || event.keyCode == 126 else { return false }
        library.moveFolderChoice(event.keyCode == 125 ? 1 : -1)
        return true
    }

    /// Возвращает true, если клавиша принадлежит просмотрщику.
    static func perform(_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false,
                        _ library: Library, _ player: PlayerModel) -> Bool {
        let flags = modifiers.intersection([.command, .control, .option, .shift])
        guard library.isStarted else {
            // Экран структуры: Enter начинает отбор.
            guard flags.isEmpty, keyCode == 36 || keyCode == 76, !library.isScanning, !library.clips.isEmpty else { return false }
            if !isRepeat { library.start() }
            return true
        }
        let clip = library.selected
        let duration = clip?.duration ?? 0
        let frame = clip?.frameSeconds ?? 0.04
        let playable = clip.map { $0.kind != .photo && $0.playable != false } ?? false

        if flags == .shift, playable, keyCode == 123 || keyCode == 124 {
            let step = keyCode == 124 ? 1.0 : -1.0
            player.seek(min(max(0, player.time + step), max(0, duration - frame)))
            return true
        }
        guard flags.isEmpty else { return false }
        // Пока открыто поле папки, буквы и цифры не команды.
        if library.folderQuery != nil, ![36, 76, 53].contains(keyCode) { return true }

        // Удержание повторяет только навигацию: зажатый X не должен отправить в брак весь архив.
        switch keyCode {
        case 123, 126: library.selectNeighbour(-1); return true
        case 124, 125: library.selectNeighbour(1); return true
        case 43: if playable { player.step(-1, frameSeconds: frame, duration: duration) }; return true
        case 47: if playable { player.step(1, frameSeconds: frame, duration: duration) }; return true
        default: break
        }

        // Цифры основного ряда и цифрового блока.
        let digits: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
                                     83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9]
        let action: () -> Void
        switch keyCode {
        case 49: action = { if playable { player.toggle(duration: duration) } }
        case 38: action = { if playable { player.shuttle(-1, duration: duration) } }
        case 40: action = { player.pause() }
        case 37: action = { if playable { player.shuttle(1, duration: duration) } }
        case 34: action = { library.setIn(player.time) }
        case 31: action = { library.setOut(player.time) }
        case 36, 76: action = { if library.folderQuery != nil { library.choose() } else if library.hasMarks { library.saveSegment(at: player.time) } else { library.approve() } }
        case 7: action = { library.reject() }
        case 3: action = { if clip != nil { library.folderQuery = "" } }
        case 11: action = { library.blackBackground.toggle() }
        case _ where digits[keyCode] != nil: action = { library.place(digit: digits[keyCode]!) }
        case 53: action = { library.folderQuery = nil; library.clearMarks(); library.selectedSegmentID = nil }
        case 51, 117: action = { if let id = library.selectedSegmentID { library.deleteSegment(id) } }
        default: return false
        }
        if !isRepeat { action() }
        return true
    }
}
