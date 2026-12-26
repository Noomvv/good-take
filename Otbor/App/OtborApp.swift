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
                Button("Таймлайн для Resolve…") { library.exportTimeline() }
                    .keyboardShortcut("e").disabled(library.archive == nil)
            }
            CommandGroup(replacing: .undoRedo) {
                // В тексте ⌘Z отменяет набор, во всех остальных местах последнее решение.
                Button(library.undoTitle.map { "Отменить: \($0.lowercased())" } ?? "Отменить") {
                    if !editText({ $0.undo() }) { library.undo() }
                }.keyboardShortcut("z").disabled(library.timelineDraft != nil)
                Button(library.redoTitle.map { "Повторить: \($0.lowercased())" } ?? "Повторить") {
                    if !editText({ $0.redo() }) { library.redo() }
                }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(library.timelineDraft != nil)
            }
            CommandGroup(after: .toolbar) {
                Toggle("Панель Claude", isOn: $showClaude).keyboardShortcut("j").disabled(!library.isStarted)
                Toggle("Чёрный фон (B)", isOn: Binding(get: { library.blackBackground }, set: { library.blackBackground = $0 }))
                Button("Поиск") { library.openSearch(&searching) }.keyboardShortcut("f").disabled(!library.isStarted || library.timelineDraft != nil)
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
    private var canDecide: Bool { library.isStarted && library.selected != nil && library.timelineDraft == nil }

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
        private var isPlacing = false
        private var isScheduled = false
        /// Окно переходит в полный экран или обратно: кнопки в это время не трогаем.
        private var isChangingScreen = false
        private var screenChange = 0
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            guard let window else { return }
            window.backgroundColor = .black
            func on(_ name: Notification.Name, _ object: Any, _ action: @escaping @MainActor (Probe) -> Void) {
                tokens.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { if let self { action(self) } }
                })
            }
            for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                on(name, window) { $0.placeButtons() }
            }
            for name in [NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] { on(name, window) { $0.beginScreenChange() } }
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] { on(name, window) { $0.isChangingScreen = false; $0.placeButtons() } }
            // Система возвращает кнопки в угол и сама, например когда меняется заголовок окна.
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
            if let bar = buttons.first?.superview, let container = bar.superview {
                for view in buttons + [bar, container] {
                    view.postsFrameChangedNotifications = true
                    on(NSView.frameDidChangeNotification, view) { $0.placeButtonsLater() }
                }
            }
            placeButtons()
            DispatchQueue.main.async { [weak self] in self?.placeButtons() }
        }

        /// О сорванном переходе система сообщает только делегату окна, а он принадлежит SwiftUI. Поэтому ждём не дольше двух секунд.
        private func beginScreenChange() {
            isChangingScreen = true
            screenChange += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, screenChange] in
                guard let self, isChangingScreen, self.screenChange == screenChange else { return }
                isChangingScreen = false
                placeButtons()
            }
        }

        /// Система двигает кнопки по одной, поэтому ждём, пока она закончит.
        private func placeButtonsLater() {
            guard !isPlacing, !isScheduled, !isChangingScreen else { return }
            isScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                isScheduled = false
                if !isChangingScreen { placeButtons() }
            }
        }

        private func placeButtons() {
            guard !isPlacing, let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton), let bar = close.superview, let container = bar.superview else { return }
            isPlacing = true
            defer { isPlacing = false }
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
