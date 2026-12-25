import SwiftUI

struct Inspector: View {
    var library: Library
    var player: PlayerModel
    var clip: Clip

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(clip.name).font(.system(size: 15, weight: .semibold)).textSelection(.enabled).lineLimit(3)
                    Text(facts).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    Label(statusText, systemImage: statusSymbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(clip.isDraft ? Theme.mark : Theme.color(clip.status))
                        .padding(.top, 3)
                }

                if clip.kind != .photo, clip.playable != false {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Отрезки").font(.system(size: 13, weight: .semibold))
                        if clip.segments.isEmpty {
                            Text("Отметьте начало и конец клавишами I и O, затем нажмите Enter. Отрезков может быть несколько. Без них клип годится целиком.")
                                .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(clip.segments) { segment in
                            SegmentCard(library: library, player: player, clip: clip, segment: segment)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Заметка").font(.system(size: 13, weight: .semibold))
                    NoteField(prompt: "Что в кадре, для чего подойдёт", text: clip.note) { library.setNote($0, clip: clip.id) }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.panel)
    }

    private var facts: String {
        var parts: [String] = []
        if let w = clip.width, let h = clip.height { parts.append("\(w)×\(h)") }
        if clip.kind == .video, clip.frameDuration != nil { parts.append("\(clip.fps.formatted(.number.precision(.fractionLength(0...2)))) к/с") }
        parts.append(clip.fileSize.formatted(.byteCount(style: .file)))
        if clip.kind == .video, clip.hasAudio == false { parts.append("без звука") }
        return parts.joined(separator: ", ")
    }

    private var statusText: String {
        switch clip.status {
        case .new: clip.isDraft ? "Отрезки есть, клип ещё не одобрен" : "Ещё не разобран"
        case .approved: "Лежит в папке «\(Archive.approvedFolder)»"
        case .rejected: "Лежит в папке «\(Archive.rejectedFolder)»"
        }
    }

    private var statusSymbol: String {
        switch clip.status {
        case .new: clip.isDraft ? "pencil.circle" : "circle.dashed"
        case .approved: "checkmark.circle.fill"
        case .rejected: "xmark.circle.fill"
        }
    }
}

private struct SegmentCard: View {
    var library: Library
    var player: PlayerModel
    var clip: Clip
    var segment: Segment

    /// Часы показываем, только если клип длиннее часа.
    private func brief(_ timecode: String) -> String {
        (clip.duration ?? 0) < 3600 ? String(timecode.dropFirst(3)) : timecode
    }

    var body: some View {
        let selected = library.selectedSegmentID == segment.id
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    library.selectedSegmentID = segment.id
                    player.pause()
                    player.seek(segment.start)
                    releaseFocus()
                } label: {
                    HStack {
                        Text("\(brief(segment.startTimecode)) – \(brief(segment.endTimecode))")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .lineLimit(1).minimumScaleFactor(0.8)
                        Spacer()
                        Text(Timecode.short(segment.duration)).font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Перейти к началу отрезка")
                Button { library.deleteSegment(segment.id) } label: { Image(systemName: "trash").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.secondary)
                    .help("Убрать отрезок (Delete)").accessibilityLabel("Убрать отрезок")
            }
            NoteField(prompt: "Заметка к отрезку", text: segment.note, compact: true) {
                library.setNote($0, segment: segment.id, clip: clip.id)
            }
        }
        .padding(10)
        .background(Theme.raised.opacity(selected ? 1 : 0.5), in: .rect(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.approve.opacity(selected ? 0.8 : 0), lineWidth: 1.2))
    }
}

/// Enter заканчивает ввод и возвращает клавиатуру просмотрщику.
private struct NoteField: View {
    var prompt: String
    var text: String
    var compact = false
    var onChange: (String) -> Void

    var body: some View {
        TextField(prompt, text: Binding(get: { text }, set: onChange), axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .lineLimit(compact ? 1...4 : 3...8)
            .onSubmit { releaseFocus() }
            .onExitCommand { releaseFocus() }
            .padding(compact ? 0 : 10)
            .background(Theme.raised.opacity(compact ? 0 : 0.5), in: .rect(cornerRadius: 9))
    }
}
