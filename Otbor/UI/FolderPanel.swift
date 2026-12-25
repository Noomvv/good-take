import SwiftUI

/// «Годится, в папку»: рядом с горизонтальным видео ряд карточек, рядом с вертикальным столбец.
struct FolderPanel: View {
    var library: Library
    var clip: Clip
    var vertical: Bool
    /// Высота карточек в ряду.
    var cardHeight: CGFloat = 116

    var body: some View {
        Group {
            if library.folderQuery != nil {
                FolderSearch(library: library, clip: clip, vertical: vertical)
            } else if vertical {
                column
            } else {
                row
            }
        }
        .glass()
    }

    /// Что отмечено зелёным: место, где клип лежит сейчас, либо действие по Enter.
    private func isHere(_ folder: String?) -> Bool { clip.status == .approved ? clip.folder == folder : folder == nil }
    private var title: String { clip.status == .approved ? "Лежит в папке" : "Годится, в папку" }
    private var origin: String {
        let folder = (clip.originalPath as NSString).deletingLastPathComponent
        return folder.isEmpty ? "вне папок" : folder.replacingOccurrences(of: "/", with: " / ")
    }
    /// После одобрения Enter листает дальше, поэтому у «Как лежит» его больше нет.
    private var asIsKey: String? { clip.status == .approved ? nil : "⏎" }

    private var row: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(.white.opacity(0.9))
                Spacer()
                Button { library.folderQuery = "" } label: {
                    HStack(spacing: 6) { Text("F").fontWeight(.semibold); Text("другая или новая") }.font(.system(size: 13)).foregroundStyle(Theme.secondary).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel("Другая или новая папка")
            }
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    Button { library.place(in: nil) } label: { asIsCard }.buttonStyle(.plain)
                    ForEach(library.folders, id: \.self) { name in
                        Button { library.place(in: name) } label: { card(name) }.buttonStyle(.plain)
                            .accessibilityLabel("В папку \(name), клипов \(library.count(inFolder: name))")
                    }
                    if library.folders.isEmpty {
                        Button { library.folderQuery = "" } label: { newCard }.buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(height: cardHeight)
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 18)
    }

    private var asIsCard: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let asIsKey { KeyCap(key: asIsKey, tone: .approve) }
            Spacer(minLength: 0)
            Text("Как лежит").font(.system(size: 14, weight: .bold))
            Text(origin).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle)
        }
        .padding(9)
        .frame(width: 158, height: cardHeight, alignment: .leading)
        .background(isHere(nil) ? Theme.approve.opacity(0.17) : Theme.field, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay { if isHere(nil) { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.approve, lineWidth: 1.5) } }
        .contentShape(.rect)
    }

    private var newCard: some View {
        VStack(alignment: .leading, spacing: 1) {
            KeyCap(key: "F")
            Spacer(minLength: 0)
            Text("Новая папка").font(.system(size: 14, weight: .bold))
            Text("например, под ролик").font(.system(size: 13)).foregroundStyle(Theme.secondary)
        }
        .padding(9)
        .frame(width: 158, height: cardHeight, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.3), style: .init(lineWidth: 1.5, dash: [5, 4])))
        .contentShape(.rect)
    }

    private func highlighted(_ name: String) -> Bool { library.lastPlaced?.folder == name || (clip.status == .approved && clip.folder == name) }

    private func card(_ name: String) -> some View {
        ZStack(alignment: .bottomLeading) {
            FolderCover(library: library, folder: name)
            LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .init(x: 0.5, y: 0.25), endPoint: .bottom)
            VStack(alignment: .leading, spacing: 1) {
                if let digit = library.digit(of: name) { KeyCap(key: "\(digit)", tone: .onImage) }
                Spacer(minLength: 0)
                Text(name).font(.system(size: 14, weight: .bold)).lineLimit(1)
                CountText(library: library, folder: name)
            }
            .padding(9)
        }
        .frame(width: 138, height: cardHeight)
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
        .overlay { if highlighted(name) { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.approve, lineWidth: 2.5) } }
        .contentShape(.rect)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 15, weight: .bold)).padding(.leading, 6).padding(.bottom, 10)
            Button { library.place(in: nil) } label: {
                HStack(spacing: 12) {
                    if let asIsKey { KeyCap(key: asIsKey, tone: .approve) } else { Image(systemName: "folder").frame(width: 26) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Как лежит").font(.system(size: 14, weight: .semibold))
                        Text(origin).font(.system(size: 12.5)).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9).frame(height: 50)
                .background(isHere(nil) ? Theme.approve.opacity(0.17) : .clear, in: .rect(cornerRadius: 14, style: .continuous))
                .overlay { if isHere(nil) { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.approve, lineWidth: 1.5) } }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            ViewThatFits(in: .vertical) {
                folderRows
                ScrollView { folderRows }.scrollIndicators(.never)
            }
            .padding(.vertical, 8)
            Rectangle().fill(.white.opacity(0.13)).frame(height: 1)
            Button { library.folderQuery = "" } label: {
                HStack(spacing: 12) { KeyCap(key: "F"); Text("Другая или новая").font(.system(size: 14, weight: .semibold)); Spacer(minLength: 0) }
                    .padding(.horizontal, 9).frame(height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain).padding(.top, 6)
        }
        .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 10)
    }

    private var folderRows: some View {
        VStack(spacing: 2) {
            ForEach(library.folders, id: \.self) { name in
                Button { library.place(in: name) } label: {
                    HStack(spacing: 11) {
                        KeyCap(key: library.digit(of: name).map(String.init) ?? "·")
                        FolderCover(library: library, folder: name).frame(width: 40, height: 52).clipShape(.rect(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            CountText(library: library, folder: name)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9).frame(height: 66)
                    .overlay { if highlighted(name) { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.approve, lineWidth: 1.5) } }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("В папку \(name), клипов \(library.count(inFolder: name))")
            }
        }
    }
}

private struct CountText: View {
    var library: Library
    var folder: String

    var body: some View {
        let count = library.count(inFolder: folder)
        let fresh = library.lastPlaced?.folder == folder && count > 0
        HStack(spacing: 4) {
            Text("\(fresh ? count - 1 : count)").foregroundStyle(.white.opacity(0.85))
            if fresh { Text("+1").fontWeight(.bold).foregroundStyle(Theme.approve) }
        }
        .font(.system(size: 13)).monospacedDigit()
    }
}

/// Обложка папки: последний клип в ней.
struct FolderCover: View {
    var library: Library
    var folder: String

    var body: some View {
        if let archive = library.archive,
           let clip = library.clips.last(where: { $0.status == .approved && $0.folder == folder && $0.playable == true && $0.kind != .audio && !$0.isMissing }) {
            Thumbnail(clip: clip, url: archive.url(clip.path)).id(clip.id)
        } else {
            Color.white.opacity(0.1).overlay { Image(systemName: "folder").font(.system(size: 18)).foregroundStyle(.white.opacity(0.45)) }
        }
    }
}

/// Поле «В какую папку»: найти или создать, не отрывая рук от клавиатуры.
private struct FolderSearch: View {
    @Bindable var library: Library
    var clip: Clip
    var vertical: Bool
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if vertical {
                VStack(alignment: .leading, spacing: 12) {
                    field
                    ViewThatFits(in: .vertical) { options; ScrollView { options }.scrollIndicators(.never) }
                    Rectangle().fill(.white.opacity(0.13)).frame(height: 1)
                    destination
                    hint
                }
            } else {
                HStack(alignment: .top, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) { field; Spacer(minLength: 0); hint }.frame(width: 220)
                    ScrollView { options }.scrollIndicators(.never)
                    destination.frame(width: 180, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 14)
        .onAppear { focused = true }
        .onChange(of: focused) { _, on in library.folderFieldActive = on }
        .onDisappear { library.folderFieldActive = false; releaseFocus() }
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("В какую папку").font(.system(size: 15, weight: .bold))
            TextField("Имя папки", text: Binding(get: { library.folderQuery ?? "" }, set: { if library.folderQuery != nil { library.folderQuery = $0 } }))
                .textFieldStyle(.plain).font(.system(size: 15)).focused($focused)
                .onSubmit { library.choose() }
                .onExitCommand { library.folderQuery = nil }
                .padding(.horizontal, 13).frame(height: 42)
                .modifier(FieldBackground(focused: focused))
        }
    }

    private var hint: some View { Text("Esc: вернуться к списку").font(.system(size: 12.5)).foregroundStyle(Theme.secondary) }

    private var options: some View {
        let list = library.folderOptions
        return VStack(alignment: .leading, spacing: 6) {
            if let problem = library.folderProblem {
                Text(problem).font(.system(size: 13)).foregroundStyle(Theme.rejectText).fixedSize(horizontal: false, vertical: true)
            } else if list.isEmpty {
                Text("Папок ещё нет, напишите имя первой").font(.system(size: 13)).foregroundStyle(Theme.secondary)
            } else if case .create = list.first {
                Text("Такой папки ещё нет").font(.system(size: 13)).foregroundStyle(Theme.secondary)
            }
            ForEach(Array(list.enumerated()), id: \.element) { i, option in
                Button { library.choose(option) } label: { row(option, active: i == library.folderChoice) }.buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ option: FolderOption, active: Bool) -> some View {
        HStack(spacing: 11) {
            switch option {
            case .existing(let name): KeyCap(key: active ? "⏎" : library.digit(of: name).map(String.init) ?? "·", tone: active ? .approve : .plain)
            case .create: KeyCap(key: active ? "⏎" : "+", tone: active ? .approve : .plain)
            }
            VStack(alignment: .leading, spacing: 1) {
                switch option {
                case .existing(let name):
                    Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(plural(library.count(inFolder: name), "клип", "клипа", "клипов")).font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
                case .create(let name):
                    Text("Создать «\(name)»").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if library.folders.count < 9 {
                        Text("дальше по клавише \(library.folders.count + 1)").font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9).frame(height: 48)
        .background(active ? Theme.approve.opacity(0.17) : .clear, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay { if active { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.approve, lineWidth: 1.5) } }
        .contentShape(.rect)
    }

    @ViewBuilder private var destination: some View {
        let list = library.folderOptions
        let name = list.indices.contains(library.folderChoice) ? list[library.folderChoice].name : nil
        VStack(alignment: .leading, spacing: 9) {
            Text("Клип окажется здесь").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.secondary)
            HStack(spacing: 7) { Image(systemName: "folder"); Text(Archive.approvedFolder) }
            if let name {
                HStack(spacing: 7) { Image(systemName: "folder"); Text(name).fontWeight(.semibold).lineLimit(1) }.foregroundStyle(Theme.approve).padding(.leading, 18)
            }
            Text((clip.originalPath as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle).padding(.leading, name == nil ? 24 : 42)
        }
        .font(.system(size: 14))
    }
}
