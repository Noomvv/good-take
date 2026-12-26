import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var library: Library
    var player: PlayerModel
    var claude: ClaudeSession
    @Binding var showClaude: Bool
    @Binding var searching: Bool
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("claudeWide") private var claudeWide = false
    @State private var dropTarget = false

    var body: some View {
        ZStack {
            Backdrop(clip: backdropClip, url: backdropClip.flatMap { clip in library.archive?.url(clip.path) }, black: library.blackBackground)
                .gesture(WindowDragGesture())
            if let archive = library.archive, library.isStarted { workspace(archive) } else { StartScreen(library: library) }
        }
        .overlay {
            if let draft = library.timelineDraft { TimelinePanel(library: library, draft: draft).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.15), value: library.timelineDraft == nil)
        .ignoresSafeArea()
        .foregroundStyle(Theme.text)
        .environment(\.blackBackground, library.blackBackground)
        .overlay {
            if dropTarget { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.approve, lineWidth: 3).padding(6).allowsHitTesting(false) }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTarget, perform: drop)
        .alert("Не получилось", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
            Button("Понятно") {}
        } message: { Text(library.errorMessage ?? "") }
        .onChange(of: library.selected?.duration, initial: true) { _, end in player.end = end }
        .onChange(of: current, initial: true) { _, url in player.load(url, autoplay: autoplay) }
        .onChange(of: library.archive?.root) { searching = false; DispatchQueue.main.async { releaseFocus() } }
        .preferredColorScheme(.dark)
        .tint(Theme.approve)
        .navigationTitle(library.archive?.root.lastPathComponent ?? "Good Take")
    }

    /// Что должно быть в плеере. Меняется и при выборе клипа, и когда становится ясно, что файл читается.
    private var current: URL? {
        guard library.isStarted, let archive = library.archive, let clip = library.selected, clip.kind != .photo, clip.playable != false else { return nil }
        return archive.url(clip.path)
    }

    private var backdropClip: Clip? { library.selected ?? library.clips.first { !$0.isMissing && $0.kind != .audio && $0.playable == true } }

    private func workspace(_ archive: Archive) -> some View {
        GeometryReader { geo in
            let narrow = geo.size.width < 1340
            let side: CGFloat = showClaude && claudeWide ? min(620, geo.size.width - 272 - 48 - 560) : narrow ? 290 : 340
            HStack(spacing: 12) {
                Sidebar(library: library, searching: $searching).frame(width: 272).glass()
                Group {
                    if let clip = library.selected {
                        Stage(library: library, player: player, clip: clip, url: archive.url(clip.path), size: geo.size)
                    } else {
                        EmptyStage(library: library).overlay(alignment: .top) { NoticePill(library: library).padding(14) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 12) {
                    VStack(spacing: 0) {
                        if let clip = library.selected {
                            Inspector(library: library, player: player, clip: clip, url: archive.url(clip.path)).id(clip.id)
                        } else {
                            Spacer()
                        }
                        if !showClaude {
                            Button { showClaude = true } label: { PillLabel(title: "Claude", key: "⌘J", symbol: "terminal") }
                                .buttonStyle(PillStyle(wide: true)).padding(18)
                        }
                    }
                    .glass()
                    if showClaude {
                        ClaudePanel(session: claude, folder: archive.root, wide: $claudeWide) { showClaude = false; releaseFocus() }
                            .frame(height: max(260, geo.size.height * (claudeWide ? 0.62 : 0.4)))
                    }
                }
                .frame(width: side)
            }
            .padding(12)
        }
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

/// Середина окна: кадр, папки, лента. Раскладка зависит от того, вертикальный клип или горизонтальный.
private struct Stage: View {
    var library: Library
    var player: PlayerModel
    var clip: Clip
    var url: URL
    var size: CGSize

    private var vertical: Bool { (clip.height ?? 0) > (clip.width ?? 0) && clip.playable != false }

    var body: some View {
        let low = size.height < 800
        VStack(spacing: 12) {
            if vertical {
                HStack(alignment: .top, spacing: 12) {
                    BackgroundToggle(library: library, short: true).padding(.top, 8)
                    viewer.padding(.top, 8).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(alignment: .top) { NoticePill(library: library).padding(.top, 20) }
                    FolderPanel(library: library, clip: clip, vertical: true).frame(width: 246).padding(.top, 8)
                }
            } else {
                HStack {
                    BackgroundToggle(library: library, short: false)
                    Spacer(minLength: 0)
                    NoticePill(library: library)
                }
                .frame(height: 38).padding(.top, 2)
                viewer.frame(maxWidth: .infinity, maxHeight: .infinity)
                FolderPanel(library: library, clip: clip, vertical: false, cardHeight: low ? 84 : 116).frame(height: library.folderQuery == nil ? nil : 210)
            }
            Controls(library: library, player: player, clip: clip, url: url)
        }
    }

    private var viewer: some View { Viewer(library: library, player: player, clip: clip, url: url) }
}

private struct BackgroundToggle: View {
    var library: Library
    var short: Bool

    var body: some View {
        let on = library.blackBackground
        Button { library.blackBackground.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "circle.lefthalf.filled").font(.system(size: 14, weight: .semibold))
                Text(short ? "Чёрный" : "Чёрный фон").font(.system(size: 13.5, weight: .semibold))
                Text("B").font(.system(size: 12, weight: .semibold)).opacity(0.65)
            }
            .foregroundStyle(on ? .black : .white)
            .padding(.horizontal, 13).frame(height: 38)
            .background(on ? Color.white : .clear, in: .capsule)
            .glass(19)
            .fixedSize()
        }
        .buttonStyle(.plain)
        .help("Чёрный фон (B)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// «DJI_0031.MP4 теперь в «Заставки», Вернуть ⌘Z».
private struct NoticePill: View {
    var library: Library
    @State private var hovering = false

    var body: some View {
        ZStack {
            if let notice = library.notice {
                HStack(spacing: 11) {
                    if notice.tone != .neutral {
                        Image(systemName: notice.tone == .approve ? "checkmark" : "xmark").font(.system(size: 11, weight: .bold))
                            .foregroundStyle(notice.tone == .approve ? Theme.approve : Theme.rejectText)
                    }
                    Text(notice.text).font(.system(size: 13.5)).lineLimit(1).truncationMode(.middle)
                    if notice.undoable, library.undoTitle != nil {
                        Button { library.undo() } label: {
                            HStack(spacing: 6) { Text("Вернуть").fontWeight(.bold); Text("⌘Z").foregroundStyle(Theme.secondary) }.font(.system(size: 13.5)).contentShape(.rect)
                        }
                        .buttonStyle(.plain).fixedSize()
                    }
                }
                .padding(.horizontal, 16).frame(height: 38)
                .glass(19, opacity: 0.8)
                .onHover { hovering = $0 }
                .transition(.opacity)
                .task(id: "\(notice.id)\(hovering)") {
                    try? await Task.sleep(for: .seconds(4))
                    if !Task.isCancelled, !hovering { library.notice = nil }
                }
            }
        }
        .animation(.easeOut(duration: 0.18), value: library.notice)
        .onChange(of: library.notice) { hovering = false }
    }
}
