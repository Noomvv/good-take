import SwiftUI

/// Выбор папки: слева недавние, справа структура выбранной и что будет с файлами.
struct StartScreen: View {
    var library: Library

    var body: some View {
        HStack(spacing: 0) {
            RecentList(library: library).frame(width: 340).glass()
            Group {
                if let archive = library.archive { Structure(library: library, archive: archive) } else { Invitation() }
            }
            .frame(maxWidth: 992, maxHeight: 820)
            .glass(28)
            .padding(.horizontal, 36).padding(.vertical, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(12)
    }
}

private struct RecentList: View {
    var library: Library

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Good Take").font(.system(size: 26, weight: .bold)).padding(.leading, 22).padding(.top, 52).padding(.bottom, 16)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(library.recent) { item in RecentRow(library: library, item: item) }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.never)
            Text("Папку можно перетащить прямо в окно").font(.system(size: 13)).foregroundStyle(Theme.secondary).frame(maxWidth: .infinity).padding(.vertical, 12)
            Button { chooseFolder(library) } label: { PillLabel(title: "Выбрать папку", key: "⌘O", symbol: "folder") }
                .buttonStyle(PillStyle(height: 46, wide: true)).padding(.horizontal, 16).padding(.bottom, 16)
        }
    }
}

private struct RecentRow: View {
    var library: Library
    var item: RecentArchive
    @State private var image: CGImage?
    @State private var hovering = false

    var body: some View {
        let ready = item.place == .ready
        let current = library.archive?.root.path == item.path
        Button { library.open(item.url) } label: {
            HStack(spacing: 13) {
                Color.white.opacity(0.1)
                    .overlay {
                        if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } else {
                            Image(systemName: ready ? "folder" : "externaldrive.badge.xmark").foregroundStyle(.white.opacity(0.5))
                        }
                    }
                    .frame(width: 48, height: 62).clipShape(.rect(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(item.summary).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if ready, item.begun { ProgressRing(approved: item.approved, rejected: item.rejected, total: item.total, size: 24) }
            }
            .padding(9)
            .background(.white.opacity(current ? 0.17 : hovering && ready ? 0.08 : 0), in: .rect(cornerRadius: 16, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!ready)
        .onHover { hovering = $0 }
        .contextMenu { Button("Убрать из списка") { library.forget(item) }.disabled(current) }
        .task(id: item.cover) {
            guard ready, let cover = item.cover, let kind = Archive.kind(forExtension: (cover as NSString).pathExtension) else { return }
            image = await ThumbnailStore.shared.image(key: item.path + cover, url: Archive(root: item.url).url(cover), kind: kind, duration: nil, size: 200)
        }
    }
}

private struct Invitation: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Какую папку разобрать?").font(.system(size: 38, weight: .bold))
            Text("Выберите папку слева, нажмите ⌘O или перетащите её в окно. Подпапки и файлы любых видеоформатов подтянутся сами.")
                .font(.system(size: 16)).foregroundStyle(Theme.secondary)
            Text("Годные клипы переедут в «\(Archive.approvedFolder)», брак в «\(Archive.rejectedFolder)». Файлы не режутся и не стираются.")
                .font(.system(size: 16)).foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: 520, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct Structure: View {
    var library: Library
    var archive: Archive
    @State private var adding = false
    @State private var newName = ""
    @FocusState private var focused: Bool

    private var nodes: [FolderNode] { FolderNode.sources(library.clips, visible: library.clips, keepAll: true) }
    private var total: Int { library.clips.count { !$0.isMissing } }

    var body: some View {
        let nodes = nodes
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(archive.root.lastPathComponent).font(.system(size: 38, weight: .bold)).lineLimit(1).truncationMode(.middle)
                    Text(subtitle(nodes)).font(.system(size: 16)).foregroundStyle(Theme.secondary).padding(.top, 4)
                    if total > 0 {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20), count: 3), alignment: .leading, spacing: 22) {
                            ForEach(nodes) { FolderCard(node: $0, archive: archive, height: nodes.count > 3 ? 150 : 236) }
                        }
                        .padding(.top, 24)
                        destinations.padding(.top, 28)
                        if let clip = library.clips.first(where: { !$0.isMissing && $0.originalPath.contains("/") }) ?? library.clips.first { example(clip).padding(.top, 22) }
                    }
                }
                .padding(.horizontal, 40).padding(.top, 36).padding(.bottom, 16)
            }
            .scrollIndicators(.never)
            HStack {
                Text("Файлы не режутся и не стираются, перенос можно отменить.").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                Spacer()
                Button { library.start() } label: { PillLabel(title: "Начать отбор", key: "⏎").font(.system(size: 16, weight: .semibold)).padding(.horizontal, 10) }
                    .buttonStyle(PillStyle(tone: .approve, height: 50)).disabled(total == 0 || library.isScanning)
            }
            .padding(.horizontal, 40).padding(.vertical, 22)
        }
    }

    private func subtitle(_ nodes: [FolderNode]) -> String {
        if library.isScanning { return "Читаю папку…" }
        if total == 0 { return "Здесь нет видео, фото и звука, которые можно разобрать" }
        let photos = library.clips.contains { $0.kind == .photo }
        let count = plural(total, "клип", "клипа", "клипов") + (photos ? " вместе с фото" : "")
        let folders = nodes.count { !$0.id.isEmpty }
        return folders == 0 ? count + ", без подпапок" : count + ", " + plural(folders, "папка", "папки", "папок")
    }

    private var destinations: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Папки для готового").font(.system(size: 17, weight: .bold))
                Text("Необязательно, добавить можно и во время просмотра").font(.system(size: 14)).foregroundStyle(Theme.secondary)
            }
            Flow(spacing: 10) {
                ForEach(library.folders, id: \.self) { name in
                    HStack(spacing: 10) {
                        Text(library.digit(of: name).map(String.init) ?? "·").font(.system(size: 13, weight: .semibold)).frame(width: 26, height: 26).background(.white.opacity(0.2), in: .circle)
                        Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Button { library.removeFolder(name) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                            .buttonStyle(.plain).foregroundStyle(Theme.secondary).accessibilityLabel("Убрать «\(name)»")
                    }
                    .padding(.leading, 8).padding(.trailing, 14).frame(height: 42)
                    .background(Theme.pill, in: .capsule)
                }
                if adding {
                    TextField("Имя папки", text: $newName)
                        .textFieldStyle(.plain).font(.system(size: 14, weight: .medium)).focused($focused)
                        .onSubmit(add).onExitCommand { adding = false; newName = "" }
                        .padding(.horizontal, 16).frame(width: 190, height: 42)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.75), lineWidth: 1.5))
                        .onAppear { focused = true }
                } else {
                    Button("+ Добавить") { adding = true }.buttonStyle(PillStyle(tone: .outline, height: 42))
                }
            }
        }
    }

    /// Поле остаётся открытым, чтобы завести несколько папок подряд. Enter в пустом поле закрывает его.
    private func add() {
        if newName.trimmingCharacters(in: .whitespaces).isEmpty { adding = false; releaseFocus(); return }
        if library.addFolder(newName) != nil { newName = "" }
        focused = true
    }

    private func example(_ clip: Clip) -> some View {
        let folder = (clip.originalPath as NSString).deletingLastPathComponent
        return VStack(alignment: .leading, spacing: 9) {
            Text("Куда уедет \(clip.name)" + (folder.isEmpty ? "" : " из «\(folder)»")).font(.system(size: 15, weight: .bold)).lineLimit(1).padding(.bottom, 4)
            line("⏎", .approve, "Как лежит", Archive.approvedFolder, clip.originalPath, Theme.approve)
            if let first = library.folders.first { line("1", .plain, "В папку", Archive.approvedFolder, "\(first)/\(clip.name)", Theme.approve) }
            line("X", .reject, "Брак", Archive.rejectedFolder, clip.originalPath, Theme.reject)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.field, in: .rect(cornerRadius: 16, style: .continuous))
    }

    private func line(_ key: String, _ tone: KeyCap.Tone, _ title: String, _ root: String, _ path: String, _ color: Color) -> some View {
        HStack(spacing: 12) {
            KeyCap(key: key, tone: tone)
            Text(title).font(.system(size: 14, weight: .semibold)).frame(width: 124, alignment: .leading)
            (Text(root).foregroundStyle(color).fontWeight(.semibold) + Text("/" + path)).font(.system(size: 13, design: .monospaced)).lineLimit(1).truncationMode(.middle)
        }
    }
}

private struct FolderCard: View {
    var node: FolderNode
    var archive: Archive
    var height: CGFloat

    var body: some View {
        let clips = samples
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { geo in
                HStack(spacing: 3) {
                    ForEach(Array(clips.enumerated()), id: \.element.id) { i, clip in
                        Thumbnail(clip: clip, url: archive.url(clip.path), size: i == 0 ? 640 : 320)
                            .frame(width: width(i, clips.count, geo.size.width))
                    }
                }
            }
            .frame(height: height)
            .background(.white.opacity(0.06))
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            HStack {
                Text(node.name).font(.system(size: 17, weight: .bold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(node.total)").font(.system(size: 15, weight: .semibold)).monospacedDigit()
            }
            .padding(.top, 11)
            Text(node.children.isEmpty ? "без подпапок" : node.children.map(\.name).joined(separator: ", "))
                .font(.system(size: 14)).foregroundStyle(Theme.secondary).lineLimit(1)
        }
    }

    /// Первый кадр шире остальных.
    private func width(_ i: Int, _ count: Int, _ whole: CGFloat) -> CGFloat {
        let free = whole - CGFloat(count - 1) * 3
        if count == 1 { return free }
        return i == 0 ? free * 0.46 : free * 0.54 / CGFloat(count - 1)
    }

    /// Четыре клипа, взятые равномерно по всей папке.
    private var samples: [Clip] {
        func all(_ n: FolderNode) -> [Clip] { n.clips + n.children.flatMap(all) }
        let list = all(node).filter { $0.kind != .audio && $0.playable != false }
        if list.count <= 4 { return list }
        return (0..<4).map { list[$0 * list.count / 4] }
    }
}

/// Пилюли в несколько строк.
private struct Flow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = place(proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.maxX).max() ?? 0, height: rows.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, place(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .init(frame.size))
        }
    }
    private func place(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            defer { x += size.width + spacing; line = max(line, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
