import SwiftUI

/// Лента кадров клипа. На ней видно и отмеченные отрезки, и то, что отмечается сейчас.
struct Timeline: View {
    var library: Library
    var player: PlayerModel
    var clip: Clip
    var url: URL

    @State private var frames: [CGImage?] = []
    @State private var drag: Drag?

    private enum Drag: Equatable {
        case scrub
        case edge(id: UUID, isStart: Bool, start: Double, end: Double)
    }

    private var duration: Double { max(clip.duration ?? 0, 0.001) }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width, height = geo.size.height
            ZStack(alignment: .topLeading) {
                HStack(spacing: 1) {
                    ForEach(0..<max(1, frames.count), id: \.self) { i in
                        // Картинка в overlay: так её пропорции не раздвигают ячейку.
                        Theme.raised
                            .overlay {
                                if i < frames.count, let image = frames[i] {
                                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                                }
                            }
                            .clipped()
                    }
                }
                .frame(width: width, height: height)
                .opacity(clip.segments.isEmpty && !library.hasMarks ? 0.85 : 0.38)
                .clipShape(.rect(cornerRadius: 8))

                ForEach(clip.segments) { segment in
                    let range = shown(segment)
                    let selected = segment.id == library.selectedSegmentID
                    SegmentBox(color: Theme.approve, handles: selected, strong: selected)
                        .frame(width: max(3, (range.end - range.start) / duration * width), height: height)
                        .offset(x: range.start / duration * width)
                }

                if library.hasMarks {
                    let start = library.markIn ?? 0
                    let end = library.markOut ?? max(start, player.time)
                    SegmentBox(color: Theme.mark, handles: false, strong: true)
                        .frame(width: max(3, (end - start) / duration * width), height: height)
                        .offset(x: start / duration * width)
                }

                Capsule().fill(.white)
                    .frame(width: 2.5, height: height + 10)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .offset(x: min(1, player.time / duration) * width - 1.25, y: -5)
            }
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { changed($0, width: width) }
                    .onEnded { ended($0, width: width) }
            )
            .task(id: "\(clip.id)|\(clip.duration ?? 0)|\(Int(width / 90))") { await loadFrames(count: max(4, Int(width / 90))) }
        }
        .frame(height: 58)
        .accessibilityElement()
        .accessibilityLabel("Лента клипа")
        .accessibilityValue("\(Timecode.short(player.time)) из \(Timecode.short(duration)), отмечено: \(clip.segments.count)")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1.0 : -1.0
            player.seek(min(max(0, player.time + step), duration))
        }
    }

    private func shown(_ s: Segment) -> (start: Double, end: Double) {
        if case .edge(let id, _, let start, let end) = drag, id == s.id { return (start, end) }
        return (s.start, s.end)
    }

    private func changed(_ value: DragGesture.Value, width: CGFloat) {
        let time = min(max(0, value.location.x / width * duration), duration)
        if drag == nil {
            releaseFocus()
            player.pause()
            drag = .scrub
            if let s = clip.segments.first(where: { $0.id == library.selectedSegmentID }) {
                let x = value.startLocation.x
                let left = abs(x - s.start / duration * width), right = abs(x - s.end / duration * width)
                if min(left, right) < 9 { drag = .edge(id: s.id, isStart: left < right, start: s.start, end: s.end) }
            }
        }
        switch drag {
        case .edge(let id, let isStart, var start, var end):
            if isStart { start = min(time, end - clip.frameSeconds) } else { end = max(time, start + clip.frameSeconds) }
            drag = .edge(id: id, isStart: isStart, start: max(0, start), end: min(duration, end))
            player.seek(isStart ? max(0, start) : max(0, end - clip.frameSeconds))
        default:
            player.seek(min(time, max(0, duration - clip.frameSeconds)))
        }
    }

    private func ended(_ value: DragGesture.Value, width: CGFloat) {
        defer { drag = nil }
        if case .edge(let id, _, let start, let end) = drag {
            if abs(value.translation.width) > 1 { library.resizeSegment(id, start: start, end: end) }
        } else if abs(value.translation.width) < 3 {
            let time = value.location.x / width * duration
            library.selectedSegmentID = clip.segments.first { $0.start <= time && time < $0.end }?.id
        }
    }

    private func loadFrames(count: Int) async {
        guard clip.kind == .video, clip.playable == true, let duration = clip.duration, duration > 0 else { frames = []; return }
        var result = [CGImage?](repeating: nil, count: count)
        frames = result
        for i in 0..<count {
            if Task.isCancelled { return }
            let t = duration * (Double(i) + 0.5) / Double(count)
            result[i] = await FrameExtractor.still(url, at: t, maxSize: 200, tolerance: duration / Double(count) / 2)
            if Task.isCancelled { return }
            frames = result
        }
    }
}

private struct SegmentBox: View {
    var color: Color
    var handles: Bool
    var strong: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(color.opacity(strong ? 0.34 : 0.22))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color, lineWidth: strong ? 2 : 1.2))
            .overlay {
                if handles {
                    HStack {
                        Capsule().fill(color).frame(width: 5, height: 26)
                        Spacer(minLength: 0)
                        Capsule().fill(color).frame(width: 5, height: 26)
                    }
                    .padding(.horizontal, -2)
                }
            }
    }
}
