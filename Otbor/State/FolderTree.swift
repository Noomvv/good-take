import Foundation

/// Папка в левой панели: сколько в ней разобрано и какие клипы сейчас видны.
struct FolderNode: Identifiable, Equatable {
    /// Путь папки, для папок готового это её имя. Пустая строка: файлы вне папок.
    var id: String
    var name: String
    var depth: Int
    /// Клипы текущей вкладки, лежащие прямо здесь.
    var clips: [Clip] = []
    var children: [FolderNode] = []
    /// Вместе с подпапками.
    var total = 0, left = 0, approved = 0, rejected = 0, shown = 0

    /// Дерево исходников. Прогресс считается по всем клипам, показываются только `visible`.
    static func sources(_ clips: [Clip], visible: [Clip], keepAll: Bool) -> [FolderNode] {
        var root = Builder()
        let shown = Set(visible.map(\.id))
        for clip in clips where !clip.isMissing {
            let folders = clip.originalPath.components(separatedBy: "/").dropLast()
            root.add(clip, folders[...], visible: shown.contains(clip.id))
        }
        let tree = root.build(path: "", name: "Вне папок", depth: 0)
        // Файлы, лежащие прямо в архиве, показываем отдельной строкой рядом с папками.
        var loose = tree
        loose.children = []
        loose.total = root.own.count
        loose.left = root.own.count { $0.status == .new }
        loose.approved = root.own.count { $0.status == .approved }
        loose.rejected = root.own.count { $0.status == .rejected }
        loose.shown = loose.clips.count
        let all = (loose.total > 0 ? [loose] : []) + tree.children
        return keepAll ? all : prune(all)
    }

    /// Годное по папкам назначения. Пустые папки тоже видны: в них можно положить.
    static func destinations(_ groups: [(folder: String?, clips: [Clip])], folders: [String], keepAll: Bool) -> [FolderNode] {
        var nodes = keepAll ? folders.map { FolderNode(id: "/" + $0, name: $0, depth: 0) } : []
        for group in groups {
            let id = group.folder.map { "/" + $0 } ?? ""
            let i = nodes.firstIndex { $0.id == id } ?? { nodes.append(FolderNode(id: id, name: group.folder ?? "Как лежит", depth: 0)); return nodes.count - 1 }()
            nodes[i].clips = group.clips
            nodes[i].total = group.clips.count
            nodes[i].approved = group.clips.count
            nodes[i].shown = group.clips.count
        }
        return nodes
    }

    private static func prune(_ nodes: [FolderNode]) -> [FolderNode] {
        nodes.filter { $0.shown > 0 }.map { node in
            var node = node
            node.children = prune(node.children)
            return node
        }
    }

    private struct Builder {
        var own: [Clip] = []
        var visible: [Clip] = []
        var order: [String] = []
        var folders: [String: Builder] = [:]

        mutating func add(_ clip: Clip, _ path: ArraySlice<String>, visible shown: Bool) {
            guard let first = path.first else {
                own.append(clip)
                if shown { visible.append(clip) }
                return
            }
            if folders[first] == nil { order.append(first) }
            folders[first, default: Builder()].add(clip, path.dropFirst(), visible: shown)
        }

        func build(path: String, name: String, depth: Int) -> FolderNode {
            var node = FolderNode(id: path, name: name, depth: depth, clips: visible)
            node.children = order.map {
                folders[$0]!.build(path: path.isEmpty ? $0 : path + "/" + $0, name: $0, depth: path.isEmpty ? 0 : depth + 1)
            }
            node.total = own.count + node.children.reduce(0) { $0 + $1.total }
            node.left = own.count { $0.status == .new } + node.children.reduce(0) { $0 + $1.left }
            node.approved = own.count { $0.status == .approved } + node.children.reduce(0) { $0 + $1.approved }
            node.rejected = own.count { $0.status == .rejected } + node.children.reduce(0) { $0 + $1.rejected }
            node.shown = visible.count + node.children.reduce(0) { $0 + $1.shown }
            return node
        }
    }
}

/// Архив в списке недавних. Цифры запоминаются, чтобы показать их, не открывая папку.
struct RecentArchive: Codable, Equatable, Identifiable {
    var path: String
    var total = 0, left = 0, approved = 0, rejected = 0
    var begun = false
    /// Файл для миниатюры, относительно папки.
    var cover: String?

    var id: String { path }
    var url: URL { URL(filePath: path, directoryHint: .isDirectory) }
    var name: String { url.lastPathComponent }

    enum Place: Equatable { case ready, noDisk(String), noFolder }
    var place: Place {
        if FileManager.default.fileExists(atPath: path) { return .ready }
        let parts = path.components(separatedBy: "/")
        if parts.count > 2, parts[1] == "Volumes", !FileManager.default.fileExists(atPath: "/Volumes/" + parts[2]) { return .noDisk(parts[2]) }
        return .noFolder
    }

    var summary: String {
        switch place {
        case .noDisk(let name): return "диск \(name) не подключён"
        case .noFolder: return "папка не найдена"
        case .ready: break
        }
        if total == 0 { return "ещё не открывали" }
        if !begun { return "новая папка, " + plural(total, "клип", "клипа", "клипов") }
        return left == 0 ? "всё разобрано" : "осталось \(left) из \(total)"
    }
}

/// Что предложить в поле «В какую папку».
enum FolderOption: Equatable, Hashable {
    case existing(String), create(String)
    var name: String { switch self { case .existing(let n), .create(let n): n } }
}

/// «1 отрезок», «3 отрезка», «5 отрезков».
func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
    let tens = n % 100, ones = n % 10
    let word = (11...14).contains(tens) ? many : ones == 1 ? one : (2...4).contains(ones) ? few : many
    return "\(n) \(word)"
}
