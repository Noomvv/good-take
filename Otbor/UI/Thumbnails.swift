import CoreImage.CIFilterBuiltins
import SwiftUI

/// Миниатюры. Только в памяти, на диск ничего не пишем.
actor ThumbnailStore {
    static let shared = ThumbnailStore()
    private let cache = NSCache<NSString, CGImage>()
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init() { cache.countLimit = 500 }

    func image(key: String, url: URL, kind: MediaKind, duration: Double?, size: Int = 320) async -> CGImage? {
        let key = "\(key)-\(size)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        if running >= 4 { await withCheckedContinuation { waiting.append($0) } } else { running += 1 }
        defer { if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() } }
        if Task.isCancelled { return nil }
        let image: CGImage? = switch kind {
        case .photo: await Task.detached { FrameExtractor.photo(url, maxSize: size) }.value
        case .video: await FrameExtractor.still(url, at: min(1, (duration ?? 2) / 2), maxSize: CGFloat(size), tolerance: 2)
        case .audio: nil
        }
        if let image { cache.setObject(image, forKey: key) }
        return image
    }

    func image(for clip: Clip, url: URL, size: Int = 320) async -> CGImage? {
        await image(key: clip.id.uuidString, url: url, kind: clip.kind, duration: clip.duration, size: size)
    }
}

/// Картинка клипа, заполняет всё отведённое место.
struct Thumbnail: View {
    var clip: Clip
    var url: URL
    var size = 320
    @State private var image: CGImage?

    var body: some View {
        Color.white.opacity(0.08)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: clip.kind.symbol).font(.system(size: 15)).foregroundStyle(.white.opacity(0.5))
                }
            }
            .clipped()
            .task(id: "\(clip.id)\(clip.playable.map(String.init) ?? "")") {
                guard clip.playable != false else { image = nil; return }
                image = await ThumbnailStore.shared.image(for: clip, url: url, size: size)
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

/// Фон окна в цветах текущего кадра. Размываем маленькую картинку один раз, а не каждый кадр отрисовки.
struct Backdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var clip: Clip?
    var url: URL?
    var black: Bool
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color(red: 0.09, green: 0.085, blue: 0.08)
            if let image, !black {
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
                    .id(ObjectIdentifier(image))
                    .transition(.opacity)
            }
            if black { Color.black }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: image.map(ObjectIdentifier.init))
        .ignoresSafeArea()
        .task(id: "\(clip?.id.uuidString ?? "")\(clip?.playable.map(String.init) ?? "")") {
            guard let clip else { image = nil; return }
            // У звука и нечитаемых файлов кадра нет, остаётся прежний фон.
            guard let url, clip.playable != false else { return }
            guard let source = await ThumbnailStore.shared.image(for: clip, url: url), !Task.isCancelled else { return }
            let blurred = await Task.detached(priority: .userInitiated) { Backdrop.blur(source) }.value
            if !Task.isCancelled { image = blurred }
        }
    }

    private nonisolated static let context = CIContext(options: [.cacheIntermediates: false])

    nonisolated static func blur(_ source: CGImage) -> CGImage? {
        let scale = 120 / CGFloat(max(source.width, source.height))
        let small = CIImage(cgImage: source).transformed(by: .init(scaleX: scale, y: scale))
        let area = small.extent.integral
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = small.clampedToExtent()
        blur.radius = 7
        let color = CIFilter.colorControls()
        color.inputImage = blur.outputImage
        color.saturation = 1.35
        guard let vivid = color.outputImage else { return nil }
        // Чуть темнее оригинала, чтобы белый текст читался и на снегу, и на небе.
        let dim = CIFilter.colorMatrix()
        dim.inputImage = vivid
        dim.rVector = CIVector(x: 0.72, y: 0, z: 0, w: 0)
        dim.gVector = CIVector(x: 0, y: 0.72, z: 0, w: 0)
        dim.bVector = CIVector(x: 0, y: 0, z: 0.72, w: 0)
        guard let output = dim.outputImage else { return nil }
        return context.createCGImage(output, from: area.insetBy(dx: 1, dy: 1))
    }
}
