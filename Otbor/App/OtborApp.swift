import SwiftUI

@main
enum Main {
    static func main() {
        // Под тестами приложение остаётся невидимым: ни окна, ни значка в Dock.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            NSApplication.shared.setActivationPolicy(.prohibited)
            NSApplication.shared.run()
        } else {
            OtborApp.main()
        }
    }
}

struct OtborApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var library = Library()
    @State private var player = PlayerModel()
    @State private var claude = ClaudeSession()
    @State private var keys = KeyRouter()
    @State private var showClaude = false
    @AppStorage("autoplay") private var autoplay = true

    var body: some Scene {
        Window("Отбор", id: "main") {
            ContentView(library: library, player: player, claude: claude, showClaude: $showClaude)
                .frame(minWidth: 1220, minHeight: 700)
                .onAppear {
                    delegate.onQuit = { library.close(); claude.stop() }
                    keys.install(library: library, player: player)
                    if let path = ProcessInfo.processInfo.environment["OTBOR_OPEN"] {
                        library.open(URL(filePath: path, directoryHint: .isDirectory))
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in library.rescan() }
        }
        .defaultSize(width: 1440, height: 900)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Открыть папку…") { chooseFolder(library) }.keyboardShortcut("o")
                Button("Показать в Finder") { library.revealSelected() }
                    .keyboardShortcut("r").disabled(library.archive == nil)
                Divider()
                Button("Сохранить таймлайн для Resolve") { library.exportTimeline() }
                    .keyboardShortcut("e").disabled(library.archive == nil)
            }
            CommandGroup(replacing: .undoRedo) {
                // В тексте ⌘Z отменяет набор, во всех остальных местах последнее решение.
                Button(library.undoTitle.map { "Отменить: \($0.lowercased())" } ?? "Отменить") {
                    if !editText({ $0.undo() }) { library.undo() }
                }.keyboardShortcut("z")
                Button(library.redoTitle.map { "Повторить: \($0.lowercased())" } ?? "Повторить") {
                    if !editText({ $0.redo() }) { library.redo() }
                }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(after: .toolbar) {
                Toggle("Панель Claude", isOn: $showClaude).keyboardShortcut("j").disabled(library.archive == nil)
                Toggle("Сразу включать клип", isOn: $autoplay)
            }
            CommandMenu("Клип") {
                Button("Одобрить (Enter)") { library.approve() }
                Button("В брак (X)") { library.reject() }
                Button("Вернуть в новые") { library.returnToNew() }.disabled(library.selected?.status ?? .new == .new)
                Divider()
                Text("I, O: начало и конец отрезка")
                Text("J, K, L: назад, пауза, вперёд")
                Text("Запятая и точка: шаг на кадр")
                Text("Shift со стрелкой: шаг на секунду")
                Text("Стрелки: предыдущий и следующий клип")
            }
        }
    }

    /// Если курсор в тексте, отмена относится к набору. Возвращает true, когда команда ушла туда.
    private func editText(_ command: (UndoManager) -> Void) -> Bool {
        guard let text = NSApp.keyWindow?.firstResponder as? NSTextView else { return false }
        if let manager = text.undoManager { command(manager) }
        return true
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onQuit: () -> Void = {}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { onQuit() }
}
