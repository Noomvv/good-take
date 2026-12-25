import SwiftUI

struct Sidebar: View {
    @Bindable var library: Library
    @Binding var searching: Bool
    /// Что человек раскрыл или свернул сам. Остальное следует за выбранным клипом.
    @State private var manual: [String: Bool] = [:]
    @FocusState private var searchFocused: Bool

    var body: some View {
        let nodes = library.tree
        let rows = flatten(nodes)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Menu {
                    ForEach(library.recent.filter { $0.path != library.archive?.root.path }) { item in
                        Button(item.name) { library.open(item.url) }.disabled(item.place != .ready)
                    }
                    Divider()
                    Button("Выбрать папку…") { chooseFolder(library) }
                } label: {
                    Text(library.archive?.root.lastPathComponent ?? "").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                        .lineLimit(1).truncationMode(.middle)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help("Открыть другую папку (⌘O)")
                Spacer(minLength: 0)
                Button { searching.toggle() } label: { Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .semibold)) }
                    .buttonStyle(IconStyle(active: !library.search.isEmpty)).help("Поиск (⌘F)").accessibilityLabel("Поиск")
            }
            .padding(.leading, 20).padding(.trailing, 14)
            .frame(height: 36)
            .padding(.top, 42)

            StatusTabs(library: library).padding(.horizontal, 12).padding(.top, 10)

            if searching {
                HStack(spacing: 6) {
                    TextField("Имя, папка или заметка", text: $library.search)
                        .textFieldStyle(.plain).font(.system(size: 14)).focused($searchFocused)
                        .onSubmit { releaseFocus() }
                        .onExitCommand { searching = false }
                    Button { searching = false } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(Theme.secondary).accessibilityLabel("Закрыть поиск")
                }
                .padding(.horizontal, 12).frame(height: 36)
                .modifier(FieldBackground(focused: searchFocused))
                .padding(.horizontal, 12).padding(.top, 10)
                .onAppear { searchFocused = true }
            }

            if nodes.isEmpty {
                Text(emptyText).font(.system(size: 14)).foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center).padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { row in
                                switch row.content {
                                case .folder(let node, let open):
                                    FolderRow(library: library, node: node, open: open, current: node.id == currentID, status: library.filter) { manual[node.id] = !open }
                                case .clips(let clips):
                                    ClipGrid(library: library, clips: clips)
                                }
                            }
                        }
                        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 12)
                    }
                    .scrollIndicators(.never)
                    .onChange(of: library.selectedID) { _, id in
                        if let id = currentID { for path in ancestors(id) where manual[path] == false { manual[path] = nil } }
                        guard let id else { return }
                        DispatchQueue.main.async {
                            guard let row = flatten(library.tree).first(where: { $0.contains(id) }) else { return }
                            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(row.id) }
                        }
                    }
                }
            }

            timelineButton.padding(12)
        }
        .onChange(of: library.archive?.root) { manual = [:] }
        .onChange(of: library.filter) { manual = [:] }
        .onChange(of: searching) { _, on in if !on { library.search = ""; releaseFocus() } }
    }

    // MARK: Строки

    private struct Row: Identifiable {
        enum Content { case folder(FolderNode, open: Bool), clips([Clip]) }
        var id: String
        var content: Content
        func contains(_ clip: Clip.ID) -> Bool {
            if case .clips(let list) = content { return list.contains { $0.id == clip } }
            return false
        }
    }

    private var currentID: String? { library.selected.map { library.treeID(of: $0) } }

    private func ancestors(_ id: String) -> [String] {
        if id.isEmpty || id.hasPrefix("/") { return [id] }
        var parts = id.components(separatedBy: "/"), result: [String] = []
        while !parts.isEmpty { result.append(parts.joined(separator: "/")); parts.removeLast() }
        return result
    }

    private func flatten(_ nodes: [FolderNode]) -> [Row] {
        let onPath = Set(currentID.map(ancestors) ?? [])
        var rows: [Row] = []
        func grid(_ node: FolderNode) {
            for start in stride(from: 0, to: node.clips.count, by: 3) {
                rows.append(Row(id: "\(node.id)#\(start)", content: .clips(Array(node.clips[start..<min(start + 3, node.clips.count)]))))
            }
        }
        func walk(_ nodes: [FolderNode]) {
            for node in nodes {
                let open = manual[node.id] ?? (!library.search.isEmpty || onPath.contains(node.id))
                rows.append(Row(id: "folder:" + node.id, content: .folder(node, open: open)))
                if open { grid(node); walk(node.children) }
            }
        }
        // Архив без подпапок показываем сразу сеткой.
        if nodes.count == 1, nodes[0].id.isEmpty, library.filter != .approved { grid(nodes[0]) } else { walk(nodes) }
        return rows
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

    @ViewBuilder private var timelineButton: some View {
        let label = PillLabel(title: "Таймлайн в Resolve", key: "⌘E", symbol: "square.and.arrow.up")
        if library.folders.isEmpty {
            Button { library.exportTimeline() } label: { label }.buttonStyle(PillStyle(wide: true))
        } else {
            Menu {
                Button("Всё годное") { library.exportTimeline() }
                Divider()
                ForEach(library.folders, id: \.self) { name in
                    Button("«\(name)», \(library.count(inFolder: name))") { library.exportTimeline(.folder(name)) }
                        .disabled(library.count(inFolder: name) == 0)
                }
                Button("Без папки, \(library.count(inFolder: nil))") { library.exportTimeline(.loose) }.disabled(library.count(inFolder: nil) == 0)
            } label: { label }
            .menuStyle(.button).buttonStyle(PillStyle(wide: true)).menuIndicator(.hidden)
        }
    }
}

private struct StatusTabs: View {
    @Bindable var library: Library

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Status.allCases, id: \.self) { status in
                let active = library.filter == status
                Button { library.filter = status; releaseFocus() } label: {
                    Text("\(status.title) \(library.count(status))")
                        .font(.system(size: 13, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(active ? .white : .white.opacity(0.85))
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background(active ? .white.opacity(0.24) : .clear, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.black.opacity(0.28), in: .capsule)
    }
}

private struct FolderRow: View {
    var library: Library
    var node: FolderNode
    var open: Bool
    var current: Bool
    var status: Status
    var toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(Theme.secondary).frame(width: 14)
                Text(node.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if status == .new, node.left == 0 {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.approve).accessibilityLabel("разобрано")
                } else {
                    Text("\(status == .new && library.search.isEmpty ? node.left : node.shown)").font(.system(size: 13)).monospacedDigit().foregroundStyle(Theme.secondary)
                }
                if status == .approved {
                    if let digit = library.digit(of: node.name), node.id.hasPrefix("/") {
                        Text("\(digit)").font(.system(size: 11, weight: .bold)).frame(width: 20, height: 20).background(.white.opacity(0.2), in: .rect(cornerRadius: 6))
                    }
                } else {
                    ProgressRing(approved: node.approved, rejected: node.rejected, total: node.total)
                }
            }
            .padding(.leading, 6 + CGFloat(min(node.depth, 4)) * 18).padding(.trailing, 10)
            .frame(height: 36)
            .background(.white.opacity(current ? 0.16 : hovering ? 0.07 : 0), in: .rect(cornerRadius: 11, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            if status == .approved, node.id.hasPrefix("/") {
                Button("Таймлайн из «\(node.name)»") { library.exportTimeline(.folder(node.name)) }.disabled(node.total == 0)
                Button("Убрать пустую папку из списка") { library.removeFolder(node.name) }.disabled(library.count(inFolder: node.name) > 0)
            }
        }
        .accessibilityValue(open ? "раскрыта" : "свёрнута")
    }
}

private struct ClipGrid: View {
    var library: Library
    var clips: [Clip]

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<3, id: \.self) { i in
                if i < clips.count, let archive = library.archive {
                    ClipTile(clip: clips[i], url: archive.url(clips[i].path), selected: clips[i].id == library.selectedID)
                        .onTapGesture { library.selectedID = clips[i].id; releaseFocus() }
                } else {
                    Color.clear
                }
            }
        }
        .frame(height: 112)
        .padding(.horizontal, 6)
        .padding(.vertical, 3.5)
    }
}

private struct ClipTile: View {
    var clip: Clip
    var url: URL
    var selected: Bool
    @State private var hovering = false

    var body: some View {
        Thumbnail(clip: clip, url: url)
            .overlay(alignment: .bottomTrailing) {
                Text(caption).font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
                    .shadow(color: .black, radius: 2).shadow(color: .black.opacity(0.6), radius: 1)
                    .padding(6)
            }
            .overlay(alignment: .topLeading) {
                if clip.isDraft { Circle().fill(Theme.mark).frame(width: 9, height: 9).shadow(radius: 2).padding(7).help("Есть отрезки, клип ещё не одобрен") }
            }
            .brightness(hovering && !selected ? 0.06 : 0)
            .clipShape(.rect(cornerRadius: 9, style: .continuous))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white, lineWidth: 3).padding(-3) }
            }
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .help(clip.playable == false ? "\(clip.name), macOS не открывает этот формат" : clip.name)
            .accessibilityElement()
            .accessibilityLabel("\(clip.name), \(caption)\(clip.isDraft ? ", есть отрезки" : "")")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var caption: String {
        if clip.playable == false { return (clip.name as NSString).pathExtension.uppercased() }
        if clip.kind == .photo { return "фото" }
        return clip.duration.map(Timecode.short) ?? ""
    }
}
