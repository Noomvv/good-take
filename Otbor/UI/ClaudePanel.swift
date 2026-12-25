import SwiftUI

struct ClaudePanel: View {
    var session: ClaudeSession
    var folder: URL
    @Binding var wide: Bool
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).accessibilityHidden(true)
                Text("Claude").font(.system(size: 14, weight: .bold)).padding(.leading, 6)
                Text(caption).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1).minimumScaleFactor(0.8).padding(.leading, 6)
                Spacer(minLength: 0)
                if session.state != .idle {
                    icon("arrow.clockwise", otherFolder ? "Перезапустить в этой папке" : "Перезапустить", active: otherFolder) { session.start(in: folder) }
                }
                icon(wide ? "arrow.right.and.line.vertical.and.arrow.left" : "arrow.left.and.right", wide ? "Уже" : "Шире") { wide.toggle() }
                icon("chevron.down", "Скрыть панель, сеанс продолжится", action: close)
            }
            .padding(.leading, 18).padding(.trailing, 10)
            .frame(height: 44)

            TerminalHost(view: session.view).padding(.horizontal, 10).padding(.bottom, 10)
        }
        .glass(tint: Color(red: 12 / 255, green: 11 / 255, blue: 11 / 255), opacity: 0.8)
        .onAppear {
            if session.state == .idle { session.start(in: folder) } else { session.focus() }
        }
    }

    private func icon(_ symbol: String, _ help: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28) }
            .buttonStyle(IconStyle(active: active)).help(help).accessibilityLabel(help).fixedSize()
    }

    private var otherFolder: Bool { session.folder.map { $0.path != folder.path } ?? false }
    private var caption: String {
        if otherFolder, let old = session.folder { return "в папке «\(old.lastPathComponent)»" }
        return session.state == .ended ? "сеанс завершён" : "работает с годным"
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
