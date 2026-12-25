import SwiftUI

/// Миниатюры списка. Только в памяти, на диск ничего не пишем.
actor ThumbnailStore {
    static let shared = ThumbnailStore()
    private let cache = NSCache<NSUUID, CGImage>()
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init() { cache.countLimit = 600 }

    func image(for clip: Clip, url: URL) async -> CGImage? {
        if let hit = cache.object(forKey: clip.id as NSUUID) { return hit }
        if running >= 4 { await withCheckedContinuation { waiting.append($0) } } else { running += 1 }
        defer { if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() } }
        if Task.isCancelled { return nil }
        let image: CGImage? = switch clip.kind {
        case .photo: await Task.detached { FrameExtractor.photo(url, maxSize: 220) }.value
        case .video: await FrameExtractor.still(url, at: min(1, (clip.duration ?? 2) / 2), maxSize: 220, tolerance: 2)
        case .audio: nil
        }
        if let image { cache.setObject(image, forKey: clip.id as NSUUID) }
        return image
    }
}

struct Thumbnail: View {
    var clip: Clip
    var url: URL
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Theme.stage
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: clip.kind.symbol).font(.system(size: 14)).foregroundStyle(Theme.secondary.opacity(0.6))
            }
        }
        .frame(width: 78, height: 46)
        .clipShape(.rect(cornerRadius: 6))
        .task(id: clip.playable) {
            guard image == nil, clip.playable != false else { return }
            image = await ThumbnailStore.shared.image(for: clip, url: url)
        }
    }
}

extension MediaKind {
    var symbol: String {
        switch self {
        case .video: "film"
        case .photo: "photo"
        case .audio: "waveform"
        }
    }
}
