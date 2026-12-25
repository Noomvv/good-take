import SwiftUI

struct ClaudePanel: View {
    var session: ClaudeSession
    var folder: URL
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Claude").font(.system(size: 13, weight: .semibold))
                Text(caption).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                Spacer()
                if session.state != .idle {
                    Button(otherFolder ? "Перезапустить в этой папке" : "Перезапустить") { session.start(in: folder) }
                        .buttonStyle(QuietButtonStyle(active: otherFolder))
                }
                Button(action: close) { Image(systemName: "chevron.down") }
                    .buttonStyle(QuietButtonStyle()).help("Скрыть панель, сеанс продолжится").accessibilityLabel("Скрыть панель")
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(Theme.panel)

            TerminalHost(view: session.view)
        }
        .onAppear {
            if session.state == .idle { session.start(in: folder) } else { session.focus() }
        }
    }

    private var otherFolder: Bool { session.folder.map { $0.path != folder.path } ?? false }
    private var caption: String {
        if otherFolder, let old = session.folder { return "работает в папке «\(old.lastPathComponent)»" }
        return session.state == .ended ? "сеанс завершён" : "видит только одобренное из «\(folder.lastPathComponent)»"
    }
}

private struct TerminalHost: NSViewRepresentable {
    var view: TerminalView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if view.superview !== container { attach(to: container) }
    }

    private func attach(to container: NSView) {
        view.removeFromSuperview()
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
    }
}
