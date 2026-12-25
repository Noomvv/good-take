import SwiftUI

struct Inspector: View {
    var library: Library
    var player: PlayerModel
    var clip: Clip
    var url: URL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(clip.name).font(.system(size: 17, weight: .bold)).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                    Text(facts).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    place
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Заметка к клипу").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.secondary)
                    NoteField(prompt: "Что в кадре, для чего подойдёт", text: clip.note, size: 15.5, lines: 2...8) { library.setNote($0, clip: clip.id) }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .modifier(FieldBackground())

                if clip.kind != .photo, clip.playable != false {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Отрезки").font(.system(size: 13, weight: .semibold)).padding(.leading, 2).padding(.bottom, 2)
                        if clip.segments.isEmpty {
                            Text("Отметьте начало и конец клавишами I и O, затем Enter. Отрезков может быть несколько. Клип с отрезком считается годным и переедет, как только вы перейдёте к другому.")
                                .font(.system(size: 13)).foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true).padding(.leading, 2)
                        }
                        ForEach(Array(clip.segments.enumerated()), id: \.element.id) { i, segment in
                            SegmentCard(library: library, player: player, clip: clip, url: url, segment: segment, number: i + 1)
                        }
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }

    @ViewBuilder private var place: some View {
        if clip.status != .new {
            HStack(spacing: 8) {
                Label(clip.status == .approved ? clip.folder ?? Archive.approvedFolder : Archive.rejectedFolder,
                      systemImage: clip.status == .approved ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(clip.status == .approved ? Theme.approve : Theme.rejectText).lineLimit(1)
                Button("Вернуть в новые") { library.returnToNew() }.buttonStyle(.plain).underline().foregroundStyle(Theme.secondary)
            }
            .font(.system(size: 13, weight: .medium)).padding(.top, 6)
        } else if clip.held == true {
            Text("Отрезки есть, но клип ждёт вашего решения: Enter или X")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.mark).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
        }
    }

    private var facts: String {
        var parts: [String] = []
        if let w = clip.width, let h = clip.height {
            let long = max(w, h), short = min(w, h)
            let size = short >= 4320 ? "8K" : short >= 2160 ? "4K" : short == 1440 ? "2.7K" : clip.kind == .video && short == 1080 ? "Full HD" : "\(w)×\(h)"
            let named = size.contains("×") || (size == "2.7K" && long > 2720) ? "\(w)×\(h)" : size
            parts.append((w > h ? "Горизонтальное " : w < h ? "Вертикальное " : "Квадратное ") + (clip.kind == .photo ? "фото " : "") + named)
        }
        if clip.kind == .video, clip.frameDuration != nil { parts.append("\(clip.fps.formatted(.number.precision(.fractionLength(0...2)))) к/с") }
        if clip.kind == .audio, let d = clip.duration { parts.append("звук " + Timecode.short(d)) }
        parts.append(clip.fileSize.formatted(.byteCount(style: .file).locale(Locale(identifier: "ru_RU"))))
        if clip.kind == .video, clip.hasAudio == false { parts.append("без звука") }
        return parts.joined(separator: ", ")
    }
}

private struct SegmentCard: View {
    var library: Library
    var player: PlayerModel
    var clip: Clip
    var url: URL
    var segment: Segment
    var number: Int
    @State private var image: CGImage?
    @State private var hovering = false

    private var vertical: Bool { (clip.height ?? 0) > (clip.width ?? 0) }

    var body: some View {
        let selected = library.selectedSegmentID == segment.id
        HStack(alignment: .top, spacing: 12) {
            if clip.kind == .video {
                Button(action: go) {
                    Color.white.opacity(0.08)
                        .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                        .frame(width: vertical ? 36 : 72, height: vertical ? 64 : 41)
                        .clipShape(.rect(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain).help("Перейти к началу отрезка").accessibilityLabel("Перейти к отрезку \(number)")
            }
            VStack(alignment: .leading, spacing: 3) {
                Button(action: go) {
                    HStack(spacing: 5) {
                        Text("\(number)").fontWeight(.bold).foregroundStyle(Theme.approve).padding(.trailing, 2)
                        Text("\(segment.duration.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "ru_RU")))) с").fontWeight(.bold)
                        Text("с \(brief(segment.startTimecode))").foregroundStyle(Theme.secondary)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 13)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).contentShape(.rect)
                }
                .buttonStyle(.plain)
                NoteField(prompt: "Заметка к отрезку", text: segment.note, size: 14, lines: 1...4) {
                    library.setNote($0, segment: segment.id, clip: clip.id)
                }
            }
            if hovering || selected {
                Button { library.deleteSegment(segment.id) } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.secondary)
                    .help("Убрать отрезок (Delete)").accessibilityLabel("Убрать отрезок")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .modifier(FieldBackground())
        .overlay { if selected { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.approve, lineWidth: 1.5) } }
        .onHover { hovering = $0 }
        .task(id: segment.start) {
            guard clip.kind == .video else { return }
            image = await FrameExtractor.still(url, at: segment.start + min(0.5, segment.duration / 2), maxSize: 160, tolerance: 0.3)
        }
    }

    private func go() {
        library.selectedSegmentID = segment.id
        player.pause()
        player.seek(segment.start)
        releaseFocus()
    }

    private func brief(_ timecode: String) -> String {
        (clip.duration ?? 0) < 3600 ? String(timecode.dropFirst(3)) : timecode
    }
}

/// Enter заканчивает ввод и возвращает клавиатуру просмотрщику.
private struct NoteField: View {
    var prompt: String
    var text: String
    var size: CGFloat
    var lines: ClosedRange<Int>
    var onChange: (String) -> Void

    var body: some View {
        TextField(prompt, text: Binding(get: { text }, set: onChange), prompt: Text(prompt).foregroundStyle(.white.opacity(0.6)), axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: size))
            .lineLimit(lines)
            .onSubmit { releaseFocus() }
            .onExitCommand { releaseFocus() }
    }
}
