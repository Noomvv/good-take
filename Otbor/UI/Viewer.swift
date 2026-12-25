import AVFoundation
import SwiftUI

/// Сам кадр: скруглённый, ровно по размеру видео, вокруг виден фон окна.
struct Viewer: View {
    var library: Library
    var player: PlayerModel
    var clip: Clip
    var url: URL

    var body: some View {
        Group {
            if clip.playable == false {
                unreadable
            } else {
                switch clip.kind {
                case .video:
                    PlayerSurface(player: player.player)
                        .background(.black)
                        .aspectRatio(ratio, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 18, style: .continuous))
                case .photo:
                    PhotoStage(url: url, ratio: ratio).id(clip.id)
                case .audio:
                    Image(systemName: "waveform").font(.system(size: 80, weight: .light)).foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: .infinity, maxHeight: .infinity).glass(18)
                }
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .contentShape(.rect)
        .onTapGesture {
            releaseFocus()
            if clip.kind != .photo, clip.playable != false { player.toggle(duration: clip.duration ?? 0) }
        }
        .accessibilityLabel(clip.name)
    }

    private var ratio: CGFloat {
        guard let w = clip.width, let h = clip.height, w > 0, h > 0 else { return 16 / 9 }
        return CGFloat(w) / CGFloat(h)
    }

    private var unreadable: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack").font(.system(size: 34)).foregroundStyle(Theme.secondary)
            Text("macOS не открывает этот формат").font(.system(size: 17, weight: .bold))
            Text("Клип можно посмотреть в другой программе и принять решение здесь. Отрезки для него отметить нельзя.")
                .font(.system(size: 14)).foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 380)
            Button { NSWorkspace.shared.open(url) } label: { PillLabel(title: "Открыть в другой программе", symbol: "arrow.up.forward.app") }
                .buttonStyle(PillStyle())
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glass(18)
    }
}

/// Когда смотреть нечего: архив разобран или вкладка пуста.
struct EmptyStage: View {
    var library: Library

    var body: some View {
        VStack(spacing: 12) {
            if library.isScanning {
                ProgressView().controlSize(.large)
                Text("Читаю папку…").font(.system(size: 15)).foregroundStyle(Theme.secondary)
            } else if library.filter == .new, !library.clips.isEmpty, library.search.isEmpty {
                ProgressRing(approved: library.count(.approved), rejected: library.count(.rejected), total: library.count(.approved) + library.count(.rejected), size: 74)
                Text("Архив разобран").font(.system(size: 26, weight: .bold)).padding(.top, 8)
                Text("Годных \(library.count(.approved)), в папке «\(Archive.rejectedFolder)» \(library.count(.rejected))")
                    .font(.system(size: 15)).foregroundStyle(Theme.secondary)
                HStack(spacing: 10) {
                    Button("Посмотреть годные") { library.filter = .approved }.buttonStyle(PillStyle())
                    Button { library.exportTimeline() } label: { PillLabel(title: "Таймлайн в Resolve", key: "⌘E") }.buttonStyle(PillStyle(tone: .approve))
                }
                .padding(.top, 10)
                .disabled(library.count(.approved) == 0)
            } else {
                Text(library.search.isEmpty ? "Здесь пока пусто" : "Ничего не нашлось").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glass()
    }
}

private struct PhotoStage: View {
    var url: URL
    var ratio: CGFloat
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .clipShape(.rect(cornerRadius: 18, style: .continuous))
            } else {
                Color.white.opacity(0.06).aspectRatio(ratio, contentMode: .fit).clipShape(.rect(cornerRadius: 18, style: .continuous))
                    .overlay { ProgressView().controlSize(.small) }
            }
        }
        .task(id: url) {
            let url = url
            image = await Task.detached(priority: .userInitiated) { FrameExtractor.photo(url, maxSize: 2800) }.value
        }
    }
}

private struct PlayerSurface: NSViewRepresentable {
    var player: AVPlayer

    final class Surface: NSView {
        let playerLayer = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = CALayer()
            layer?.addSublayer(playerLayer)
            playerLayer.videoGravity = .resizeAspect
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
        // Клики обрабатывает SwiftUI.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.playerLayer.player = player
        return view
    }
    func updateNSView(_ view: Surface, context: Context) {}
}
