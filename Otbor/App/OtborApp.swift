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
    @State private var searching = false
    @AppStorage("autoplay") private var autoplay = true

    var body: some Scene {
        Window("Good Take", id: "main") {
            ContentView(library: library, player: player, claude: claude, showClaude: $showClaude, searching: $searching)
                .frame(minWidth: 1220, minHeight: 720)
                .background(WindowChrome())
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
        .windowStyle(.hiddenTitleBar)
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
                Toggle("Панель Claude", isOn: $showClaude).keyboardShortcut("j").disabled(!library.isStarted)
                Toggle("Чёрный фон (B)", isOn: Binding(get: { library.blackBackground }, set: { library.blackBackground = $0 }))
                Button("Поиск") { searching = true }.keyboardShortcut("f").disabled(!library.isStarted)
                Toggle("Сразу включать клип", isOn: $autoplay)
            }
            CommandMenu("Клип") {
                Button("Одобрить, как лежит (Enter)") { library.approve() }.disabled(!canDecide)
                Menu("Одобрить в папку") {
                    ForEach(library.folders, id: \.self) { name in
                        Button(library.digit(of: name).map { "\(name) (\($0))" } ?? name) { library.place(in: name) }
                    }
                    Divider()
                    Button("Другая или новая… (F)") { library.folderQuery = "" }
                }.disabled(!canDecide)
                Button("В брак (X)") { library.reject() }.disabled(!canDecide)
                Button("Вернуть в новые") { library.returnToNew() }.disabled(!canDecide || library.selected?.status == .new)
                Divider()
                Text("Клип с отрезками одобряется сам, когда вы уходите к другому")
                Text("I, O: начало и конец отрезка")
                Text("J, K, L: назад, пауза, вперёд")
                Text("Запятая и точка: шаг на кадр")
                Text("Shift со стрелкой: шаг на секунду")
                Text("Стрелки: предыдущий и следующий клип")
            }
        }
    }

    /// На экране структуры решать ещё нечего.
    private var canDecide: Bool { library.isStarted && library.selected != nil }

    /// Если курсор в тексте, отмена относится к набору. Возвращает true, когда команда ушла туда.
    private func editText(_ command: (UndoManager) -> Void) -> Bool {
        // В терминале Claude ⌘Z ничего не делает и уж точно не двигает файлы.
        if NSApp.keyWindow?.firstResponder is TerminalView { return true }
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

/// Светофор стоит внутри левой панели, как в макете, а не в самом углу окна.
struct WindowChrome: NSViewRepresentable {
    final class Probe: NSView {
        private var tokens: [NSObjectProtocol] = []
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            guard let window else { return }
            window.backgroundColor = .black
            for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didBecomeKeyNotification,
                         NSWindow.didResignKeyNotification, NSWindow.didExitFullScreenNotification] {
                tokens.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.placeButtons() }
                })
            }
            placeButtons()
            DispatchQueue.main.async { [weak self] in self?.placeButtons() }
        }

        private func placeButtons() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton), let bar = close.superview, let container = bar.superview else { return }
            let height = close.frame.height + 2 * 28
            container.frame = CGRect(x: container.frame.minX, y: window.frame.height - height, width: container.frame.width, height: height)
            for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
                window.standardWindowButton(kind)?.setFrameOrigin(CGPoint(x: 30 + CGFloat(i) * 22, y: (bar.frame.height - close.frame.height) / 2))
            }
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}
