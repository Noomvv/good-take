import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var library: Library
    var player: PlayerModel
    var claude: ClaudeSession
    @Binding var showClaude: Bool
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("claudeHeight") private var claudeHeight = 300.0
    @State private var dragStart: Double?
    @State private var dropTarget = false

    var body: some View {
        Group {
            if let archive = library.archive { workspace(archive) } else { Welcome(library: library) }
        }
        .foregroundStyle(Theme.text)
        .background(Theme.window)
        .overlay {
            if dropTarget { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.approve, lineWidth: 3).padding(6).allowsHitTesting(false) }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTarget, perform: drop)
        .alert("Не получилось", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
            Button("Понятно") {}
        } message: { Text(library.errorMessage ?? "") }
        .onChange(of: current, initial: true) { _, url in player.load(url, autoplay: autoplay) }
        .onChange(of: library.archive?.root) { DispatchQueue.main.async { releaseFocus() } }
        .preferredColorScheme(.dark)
        .tint(Theme.approve)
    }

    /// Что должно быть в плеере. Меняется и при выборе клипа, и когда становится ясно, что файл читается.
    private var current: URL? {
        guard let archive = library.archive, let clip = library.selected, clip.kind != .photo, clip.playable != false else { return nil }
        return archive.url(clip.path)
    }

    private func workspace(_ archive: Archive) -> some View {
        HStack(spacing: 0) {
            Sidebar(library: library).frame(width: 290)
            Rectangle().fill(Theme.line).frame(width: 1)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        Viewer(library: library, player: player)
                            .overlay(alignment: .bottom) { NoticeBanner(library: library) }
                        if let clip = library.selected {
                            VStack(spacing: 12) {
                                if clip.kind != .photo, clip.playable == true {
                                    Timeline(library: library, player: player, clip: clip, url: archive.url(clip.path)).id(clip.id)
                                }
                                Controls(library: library, player: player, clip: clip)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 14)
                            .padding(.bottom, 10)
                        }
                    }
                    .frame(minWidth: 640)
                    if let clip = library.selected {
                        Rectangle().fill(Theme.line).frame(width: 1)
                        Inspector(library: library, player: player, clip: clip).id(clip.id).frame(width: 280)
                    }
                }
                if showClaude {
                    resizer
                    ClaudePanel(session: claude, folder: archive.root) { showClaude = false; releaseFocus() }
                        .frame(height: claudeHeight)
                }
            }
        }
        .navigationTitle(archive.root.lastPathComponent)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { chooseFolder(library) } label: { Label("Открыть папку", systemImage: "folder") }
                    .help("Открыть другую папку (⌘O)")
                Button { library.exportTimeline() } label: { Label("Таймлайн для Resolve", systemImage: "square.and.arrow.up") }
                    .help("Сохранить FCPXML для DaVinci Resolve (⌘E)")
                Toggle(isOn: $showClaude) { Label("Claude", systemImage: "terminal") }
                    .help("Панель Claude (⌘J)")
            }
        }
    }

    private var subtitle: String {
        if library.isScanning { return "читаю папку…" }
        if library.framesInWork > 0 { return "готовлю кадры для Claude" }
        return "осталось " + plural(library.count(.new), "клип", "клипа", "клипов")
    }

    private var resizer: some View {
        Rectangle().fill(Theme.line).frame(height: 1)
            .overlay(Color.clear.frame(height: 9).contentShape(.rect)
                .pointerStyle(.rowResize)
                .gesture(DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStart ?? claudeHeight
                        dragStart = start
                        claudeHeight = min(max(160, start - value.translation.height), 560)
                    }
                    .onEnded { _ in dragStart = nil }))
            .zIndex(1)
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url, (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return }
            Task { @MainActor in library.open(url) }
        }
        return true
    }
}

@MainActor func chooseFolder(_ library: Library) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.message = "Выберите папку с исходниками"
    panel.prompt = "Открыть"
    if panel.runModal() == .OK, let url = panel.url { library.open(url) }
}

private struct Welcome: View {
    var library: Library

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Какую папку разобрать?").font(.system(size: 30, weight: .semibold))
                Text("Годные клипы переедут в подпапку «\(Archive.approvedFolder)», брак в «\(Archive.rejectedFolder)». Файлы не режутся и не стираются.")
                    .font(.system(size: 14)).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: 440, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            Button { chooseFolder(library) } label: { Text("Выбрать папку").padding(.horizontal, 6) }
                .buttonStyle(DecisionButtonStyle(color: Theme.approve, filled: true))
            if !library.recent.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Недавние").font(.system(size: 12)).foregroundStyle(Theme.secondary).padding(.bottom, 2).padding(.leading, 9)
                    ForEach(library.recent, id: \.self) { url in
                        Button { library.open(url) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "folder").foregroundStyle(Theme.secondary)
                                Text(url.lastPathComponent)
                                Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                    .foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        .buttonStyle(QuietButtonStyle())
                    }
                }
                .padding(.leading, -9)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Отбор")
    }
}

private struct NoticeBanner: View {
    var library: Library

    var body: some View {
        ZStack {
            if let notice = library.notice {
                HStack(spacing: 10) {
                    Circle().fill(color(notice.tone)).frame(width: 7, height: 7)
                    Text(notice.text).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    if notice.tone != .neutral, library.undoTitle != nil {
                        Text("⌘Z отменить").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Theme.raised, in: .capsule)
                .overlay(Capsule().strokeBorder(Theme.line))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                .padding(.bottom, 16)
                .transition(.opacity)
                .task(id: notice.id) {
                    try? await Task.sleep(for: .seconds(2.2))
                    if !Task.isCancelled { library.notice = nil }
                }
            }
        }
        .animation(.easeOut(duration: 0.18), value: library.notice)
        .allowsHitTesting(false)
    }

    private func color(_ tone: Notice.Tone) -> Color {
        switch tone {
        case .approve: Theme.approve
        case .reject: Theme.reject
        case .neutral: Theme.secondary
        }
    }
}
