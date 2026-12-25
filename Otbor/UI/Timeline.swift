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
            let marked = !clip.segments.isEmpty || library.hasMarks
            ZStack(alignment: .topLeading) {
                strip(width, height).brightness(marked ? -0.05 : 0).opacity(marked ? 0.42 : 1)
                    .background(.black.opacity(0.5))
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))

                // Те же кадры в полную яркость, но только внутри отрезков.
                strip(width, height)
                    .mask(alignment: .topLeading) {
                        ZStack(alignment: .topLeading) {
                            ForEach(clip.segments) { segment in
                                let range = shown(segment)
                                Rectangle().frame(width: max(3, (range.end - range.start) / duration * width), height: height)
                                    .offset(x: range.start / duration * width)
                            }
                            if library.hasMarks {
                                Rectangle().frame(width: max(3, (draft.end - draft.start) / duration * width), height: height)
                                    .offset(x: draft.start / duration * width)
                            }
                        }
                    }

                ForEach(Array(clip.segments.enumerated()), id: \.element.id) { i, segment in
                    let range = shown(segment)
                    SegmentBox(color: Theme.approve, number: i + 1, handles: segment.id == library.selectedSegmentID)
                        .frame(width: max(6, (range.end - range.start) / duration * width) + 4, height: height + 6)
                        .offset(x: range.start / duration * width - 2, y: -3)
                }

                if library.hasMarks {
                    SegmentBox(color: Theme.mark, number: nil, handles: false)
                        .frame(width: max(6, (draft.end - draft.start) / duration * width) + 4, height: height + 6)
                        .offset(x: draft.start / duration * width - 2, y: -3)
                }

                Capsule().fill(.white)
                    .frame(width: 3, height: height + 16)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .offset(x: min(1, player.time / duration) * width - 1.5, y: -8)
            }
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { changed($0, width: width) }
                    .onEnded { ended($0, width: width) }
            )
            .task(id: "\(clip.id)|\(clip.duration ?? 0)|\(Int(width / 90))") { await loadFrames(count: max(4, Int(width / 90))) }
        }
        .frame(height: 78)
        .accessibilityElement()
        .accessibilityLabel("Лента клипа")
        .accessibilityValue("\(Timecode.short(player.time)) из \(Timecode.short(duration)), отмечено: \(clip.segments.count)")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1.0 : -1.0
            player.seek(min(max(0, player.time + step), duration))
        }
    }

    private var draft: (start: Double, end: Double) {
        let start = library.markIn ?? 0
        return (start, library.markOut ?? max(start, player.time))
    }

    private func strip(_ width: CGFloat, _ height: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<max(1, frames.count), id: \.self) { i in
                // Картинка в overlay: так её пропорции не раздвигают ячейку.
                Color.white.opacity(0.1)
                    .overlay {
                        if i < frames.count, let image = frames[i] {
                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                        } else if clip.kind == .audio {
                            Image(systemName: "waveform").foregroundStyle(.white.opacity(0.5))
                        }
                    }
                    .clipped()
            }
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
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
    var number: Int?
    var handles: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(color, lineWidth: 3)
            .overlay(alignment: .topLeading) {
                if let number {
                    Text("\(number)").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.onApprove)
                        .frame(width: 18, height: 18).background(color, in: .circle).padding(7)
                }
            }
            .overlay {
                if handles {
                    HStack {
                        Capsule().fill(color).frame(width: 7, height: 34)
                        Spacer(minLength: 0)
                        Capsule().fill(color).frame(width: 7, height: 34)
                    }
                    .padding(.horizontal, -2)
                }
            }
    }
}
