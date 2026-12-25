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
        guard library.archive != nil, library.errorMessage == nil,
              let window = event.window, window.isKeyWindow, window.canBecomeMain, window.attachedSheet == nil, !(window is NSPanel),
              !(window.firstResponder is NSText) || chooseFolder(event, library), !(window.firstResponder is TerminalView)
        else { return false }
        if window.firstResponder is NSText { return true }
        return perform(event.keyCode, event.modifierFlags, isRepeat: event.isARepeat, library, player)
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
