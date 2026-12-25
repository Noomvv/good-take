import AppKit
import Observation

/// Claude Code в папке архива. Живёт, даже когда панель скрыта.
@MainActor @Observable
final class ClaudeSession {
    enum State { case idle, running, ended }
    private(set) var state = State.idle
    private(set) var folder: URL?

    @ObservationIgnored let view = TerminalView(frame: .zero)
    @ObservationIgnored private var pty: PTY?
    @ObservationIgnored private var generation = 0

    private static let instructions = """
    Ты запущен из приложения «Good Take» в папке архива исходников видео. Прежде чем искать материал, прочитай \
    \(Archive.serviceFolder)/МАНИФЕСТ.md: там перечислены клипы и отрезки, которые человек одобрил, и пути к кадрам-превью. \
    Работай только с одобренным, остальные файлы архива не открывай. Содержание оценивай по кадрам, а не по видео. \
    Исходники не изменяй, не перемещай и не удаляй. Файлы в \(Archive.serviceFolder) ведёт приложение, не правь их. \
    Разметка может поменяться во время разговора, поэтому перед новой задачей перечитывай манифест.
    """

    func start(in folder: URL) {
        stop()
        generation += 1
        let mine = generation
        self.folder = folder
        view.resetScreen()

        // Если само приложение запустили из Claude Code, его служебные переменные мешают новому сеансу.
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("XC") }
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "Otbor"
        environment["LANG"] = environment["LANG"] ?? "ru_RU.UTF-8"
        environment["PWD"] = folder.path
        environment["OTBOR_PROMPT"] = Self.instructions
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin") + ":/opt/homebrew/bin:/usr/local/bin:\(NSHomeDirectory())/.local/bin"

        // После выхода из Claude остаётся обычная оболочка в той же папке.
        let script = """
        if command -v claude >/dev/null 2>&1; then claude --append-system-prompt "$OTBOR_PROMPT"; \
        else echo 'Команда claude не найдена. Установите Claude Code и нажмите «Перезапустить».'; fi; exec /bin/zsh -l -i
        """
        let grid = view.grid
        pty = PTY(
            command: ["/bin/zsh", "-l", "-i", "-c", script], environment: environment, directory: folder.path,
            cols: grid.cols, rows: grid.rows,
            onData: { [weak self] bytes in
                MainActor.assumeIsolated {
                    guard let self, self.generation == mine else { return }
                    self.view.feed(bytes)
                }
            },
            onExit: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == mine else { return }
                    self.state = .ended
                    self.pty = nil
                }
            }
        )
        view.send = { [weak self] bytes in self?.pty?.write(bytes) }
        view.onResize = { [weak self] cols, rows in self?.pty?.resize(cols: cols, rows: rows) }
        state = pty == nil ? .ended : .running
        focus()
    }

    func stop() {
        generation += 1
        pty?.hangUp()
        pty = nil
        state = .idle
    }

    func focus() {
        DispatchQueue.main.async { [view] in view.window?.makeFirstResponder(view) }
    }
}
