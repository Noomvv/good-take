import AVFoundation
import ImageIO
import UniformTypeIdentifiers

struct MediaInfo {
    var duration: Double?
    var width: Int?
    var height: Int?
    var frameDuration: Rational?
    var sourceStart: Rational?
    var hasAudio: Bool?
    var playable = false
}

enum MediaProbe {
    static func info(_ url: URL, kind: MediaKind) async -> MediaInfo {
        kind == .photo ? photoInfo(url) : await avInfo(url)
    }

    private static func photoInfo(_ url: URL) -> MediaInfo {
        var info = MediaInfo()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int
        else { return info }
        let rotated = (p[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        info.width = rotated ? h : w
        info.height = rotated ? w : h
        info.playable = true
        return info
    }

    private static func avInfo(_ url: URL) async -> MediaInfo {
        var info = MediaInfo()
        let asset = AVURLAsset(url: url)
        guard let (duration, playable) = try? await asset.load(.duration, .isPlayable), playable else { return info }
        info.playable = true
        if duration.isNumeric { info.duration = duration.seconds }
        info.hasAudio = ((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty == false

        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, transform, fps) = try? await track.load(.naturalSize, .preferredTransform, .nominalFrameRate) {
            let shown = size.applying(transform)
            info.width = Int(abs(shown.width).rounded())
            info.height = Int(abs(shown.height).rounded())
            info.frameDuration = FrameRates.frameDuration(fps: Double(fps))
            // Звук бывает длиннее картинки. Клип кончается там, где кончается картинка: дальше в монтаже чёрный кадр.
            if let range = try? await track.load(.timeRange), range.end.isNumeric, range.end.seconds > 0 {
                info.duration = min(info.duration ?? .infinity, range.end.seconds)
            }
        }
        info.sourceStart = await startTimecode(asset)
        return info
    }

    /// Таймкод из дорожки tmcd: Resolve сверяет по нему, где в файле начинается отрезок.
    private static func startTimecode(_ asset: AVURLAsset) async -> Rational? {
        guard let track = try? await asset.loadTracks(withMediaType: .timecode).first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        defer { reader.cancelReading() }
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample),
                  let format = CMSampleBufferGetFormatDescription(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let frame = CMTimeCodeFormatDescriptionGetFrameDuration(format)
            guard frame.isNumeric, frame.value > 0 else { return nil }
            var number: Int64
            if CMFormatDescriptionGetMediaSubType(format) == kCMTimeCodeFormatType_TimeCode64, length >= 8 {
                var raw: Int64 = 0
                guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: 8, destination: &raw) == noErr else { return nil }
                number = Int64(bigEndian: raw)
            } else if length >= 4 {
                var raw: Int32 = 0
                guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: 4, destination: &raw) == noErr else { return nil }
                number = Int64(Int32(bigEndian: raw))
            } else { return nil }
            number = max(0, number)
            return Rational(frame.value, Int64(frame.timescale)) * number
        }
        return nil
    }
}

/// Кадры-превью, по которым ИИ понимает содержание, не открывая видео.
enum FrameExtractor {
    static let folder = Archive.serviceFolder + "/кадры"

    static func folder(for clip: Clip) -> String {
        let stem = ((clip.originalPath as NSString).lastPathComponent as NSString).deletingPathExtension
        return "\(folder)/\(stem)-\(clip.id.uuidString.prefix(8).lowercased())"
    }

    static func times(start: Double, end: Double) -> [Double] {
        let length = end - start
        guard length > 0 else { return [] }
        let count = length < 0.5 ? 1 : min(6, max(3, Int((length / 4).rounded(.up))))
        return (0..<count).map { start + length * (Double($0) + 0.5) / Double(count) }
    }

    static func fileName(_ seconds: Double) -> String {
        let ms = Int((seconds * 1000).rounded())
        return String(format: "%02d-%02d-%02d.%03d.jpg", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /// Привести папку кадров клипа в соответствие с разметкой: дорисовать недостающие, убрать лишние.
    /// Возвращает клип с заполненными путями кадров.
    static func sync(_ clip: Clip, archive: Archive) async -> Clip {
        var clip = clip
        clip.frames = []
        for i in clip.segments.indices { clip.segments[i].frames = [] }
        let relative = folder(for: clip)
        let directory = archive.root.appending(path: relative, directoryHint: .isDirectory)
        let fm = FileManager.default
        var keep: Set<String> = []

        if clip.status == .approved, clip.playable != false, clip.kind != .audio {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let source = archive.url(clip.path)
            if clip.kind == .photo {
                let target = directory.appending(path: "фото.jpg")
                if fm.fileExists(atPath: target.path) || write(photo(source, maxSize: 1280), to: target) {
                    keep.insert("фото.jpg")
                    clip.frames = [relative + "/фото.jpg"]
                }
            } else {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 960, height: 960)
                generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
                generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)

                func make(_ start: Double, _ end: Double) async -> [String] {
                    var paths: [String] = []
                    for t in times(start: start, end: end) {
                        let name = fileName(t)
                        let target = directory.appending(path: name)
                        if !fm.fileExists(atPath: target.path) {
                            let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 60000)).image
                            guard write(image, to: target) else { continue }
                        }
                        keep.insert(name)
                        paths.append(relative + "/" + name)
                    }
                    return paths
                }
                if clip.segments.isEmpty {
                    clip.frames = await make(0, clip.duration ?? 0)
                } else {
                    for i in clip.segments.indices {
                        clip.segments[i].frames = await make(clip.segments[i].start, clip.segments[i].end)
                    }
                }
            }
        }

        // Чистим только собственные jpg в собственной папке.
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".jpg") && !keep.contains(name) {
            try? fm.removeItem(at: directory.appending(path: name))
        }
        rmdir(directory.path)
        return clip
    }

    static func photo(_ url: URL, maxSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize,
        ] as CFDictionary)
    }

    static func still(_ url: URL, at seconds: Double, maxSize: CGFloat, tolerance: Double) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSize, height: maxSize)
        generator.requestedTimeToleranceBefore = CMTime(seconds: tolerance, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: tolerance, preferredTimescale: 600)
        return try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 60000)).image
    }

    private static func write(_ image: CGImage?, to url: URL) -> Bool {
        guard let image,
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }
}
