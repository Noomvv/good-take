import AVFoundation
import SwiftUI

struct Viewer: View {
    var library: Library
    var player: PlayerModel

    var body: some View {
        ZStack {
            Theme.stage
            if let clip = library.selected, let archive = library.archive {
                content(clip, url: archive.url(clip.path)).id(clip.id)
            } else if !library.isScanning {
                EmptyStage(library: library)
            } else {
                ProgressView()
            }
        }
        .contentShape(.rect)
        .onTapGesture {
            releaseFocus()
            if let clip = library.selected, clip.kind != .photo { player.toggle(duration: clip.duration ?? 0) }
        }
    }

    @ViewBuilder private func content(_ clip: Clip, url: URL) -> some View {
        if clip.playable == false {
            VStack(spacing: 14) {
                Image(systemName: "film.stack").font(.system(size: 34)).foregroundStyle(Theme.secondary)
                Text("macOS не открывает этот формат").font(.system(size: 16, weight: .semibold))
                Text("Клип можно посмотреть в другой программе и принять решение здесь. Отрезки для него отметить нельзя.")
                    .font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 360)
                Button("Открыть в другой программе") { NSWorkspace.shared.open(url) }
                    .buttonStyle(DecisionButtonStyle(color: Theme.text))
            }
        } else {
            switch clip.kind {
            case .video: PlayerSurface(player: player.player)
            case .photo: PhotoStage(url: url)
            case .audio: Image(systemName: "waveform").font(.system(size: 72, weight: .light)).foregroundStyle(Theme.secondary)
            }
        }
    }
}

private struct EmptyStage: View {
    var library: Library
    var body: some View {
        VStack(spacing: 10) {
            if library.filter == .new, !library.clips.isEmpty, library.search.isEmpty {
                Image(systemName: "checkmark.circle").font(.system(size: 40, weight: .light)).foregroundStyle(Theme.approve)
                Text("Архив разобран").font(.system(size: 20, weight: .semibold))
                Text("Годных: \(library.count(.approved)), в папке «\(Archive.rejectedFolder)»: \(library.count(.rejected))")
                    .foregroundStyle(Theme.secondary)
            } else {
                Text("Здесь пусто").font(.system(size: 16)).foregroundStyle(Theme.secondary)
            }
        }
    }
}

private struct PhotoStage: View {
    var url: URL
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() } else { ProgressView().controlSize(.small) }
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
