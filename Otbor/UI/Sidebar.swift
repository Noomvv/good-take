import SwiftUI

struct Sidebar: View {
    @Bindable var library: Library

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Status.allCases, id: \.self) { status in
                    FilterTab(status: status, count: library.count(status), active: library.filter == status) {
                        library.filter = status
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary).font(.system(size: 12))
                TextField("Имя, папка или заметка", text: $library.search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .onSubmit { releaseFocus() }
                if !library.search.isEmpty {
                    Button { library.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Theme.secondary)
                        .accessibilityLabel("Очистить поиск")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Theme.raised.opacity(0.6), in: .rect(cornerRadius: 8))
            .padding(12)

            let clips = library.visible
            if clips.isEmpty {
                Spacer()
                Text(emptyText)
                    .font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center).padding(24)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(clips) { clip in
                                ClipRow(clip: clip, url: library.archive!.url(clip.path), selected: clip.id == library.selectedID)
                                    .id(clip.id)
                                    .onTapGesture { library.selectedID = clip.id; releaseFocus() }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 12)
                    }
                    .onChange(of: library.selectedID) { _, id in
                        guard let id else { return }
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) }
                    }
                }
            }
        }
        .background(Theme.panel)
    }

    private var emptyText: String {
        if library.isScanning { return "Читаю папку…" }
        if !library.search.isEmpty { return "Ничего не нашлось" }
        switch library.filter {
        case .new: return library.clips.isEmpty ? "В папке нет видео и фото" : "Новых клипов не осталось"
        case .approved: return "Одобренных клипов пока нет"
        case .rejected: return "Брака пока нет"
        }
    }
}

private struct FilterTab: View {
    var status: Status
    var count: Int
    var active: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text("\(count)")
                    .font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(active && status != .new ? Theme.color(status) : Theme.text)
                Text(status.title).font(.system(size: 11)).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(active ? Theme.raised : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(status.title), \(count)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct ClipRow: View {
    var clip: Clip
    var url: URL
    var selected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Thumbnail(clip: clip, url: url)
            VStack(alignment: .leading, spacing: 4) {
                Text(clip.name)
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    if let duration = clip.duration { Text(Timecode.short(duration)).monospacedDigit() }
                    if clip.playable == false { Text("не читается") }
                    if clip.isDraft { Text("черновик").foregroundStyle(Theme.mark) }
                    if !folder.isEmpty { Text(folder).lineLimit(1).truncationMode(.middle) }
                }
                .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                if !clip.segments.isEmpty, let duration = clip.duration, duration > 0 {
                    SegmentStrip(segments: clip.segments, duration: duration, color: clip.isDraft ? Theme.mark : Theme.approve)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .background(selected ? Theme.raised : hovering ? Color.white.opacity(0.04) : .clear, in: .rect(cornerRadius: 9))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var folder: String { (clip.originalPath as NSString).deletingLastPathComponent }
}

/// Какие места клипа отмечены, видно прямо в списке.
private struct SegmentStrip: View {
    var segments: [Segment]
    var duration: Double
    var color: Color

    var body: some View {
        Canvas { context, size in
            context.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 1.5), with: .color(.white.opacity(0.1)))
            for s in segments {
                let x = s.start / duration * size.width
                let w = max(2, s.duration / duration * size.width)
                context.fill(Path(roundedRect: CGRect(x: x, y: 0, width: w, height: size.height), cornerRadius: 1.5), with: .color(color))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

@MainActor func releaseFocus() {
    NSApp.keyWindow?.makeFirstResponder(nil)
}
