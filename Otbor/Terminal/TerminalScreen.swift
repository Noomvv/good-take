import Foundation

enum TermColor: Equatable {
    case standard
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

struct TermStyle: Equatable {
    var fg = TermColor.standard
    var bg = TermColor.standard
    var bold = false, dim = false, italic = false, underline = false, inverse = false, strike = false, hidden = false
}

struct TermCell: Equatable {
    var text: Character = " "
    var style = TermStyle()
    /// 1 обычная ячейка, 2 широкий символ, 0 его правая половина.
    var width: UInt8 = 1
}

/// Экран терминала: разбирает вывод программы и хранит сетку символов. От AppKit не зависит.
/// Покрывает подмножество xterm, нужное Claude Code и обычной оболочке.
final class TerminalScreen {
    private(set) var cols: Int
    private(set) var rows: Int
    private(set) var lines: [[TermCell]]
    private(set) var scrollback: [[TermCell]] = []
    private(set) var row = 0
    private(set) var col = 0
    private(set) var cursorVisible = true
    private(set) var applicationCursor = false
    private(set) var bracketedPaste = false
    private(set) var focusReporting = false
    private(set) var mouseTracking = false
    private(set) var mouseSGR = false
    private(set) var synchronized = false
    private(set) var isAlternate = false

    /// Ответы программе (положение курсора, возможности терминала).
    var reply: (String) -> Void = { _ in }

    private static let scrollbackLimit = 5000
    private var style = TermStyle()
    private var wrapPending = false
    private var top = 0
    private var bottom: Int
    private var autowrap = true
    private var saved: (row: Int, col: Int, style: TermStyle) = (0, 0, TermStyle())
    private var mainLines: [[TermCell]] = []
    private var mainCursor = (row: 0, col: 0)
    private var lineDrawing = false
    private var lastText: Unicode.Scalar?

    private enum State { case ground, escape, charset(Bool), csi, string(osc: Bool), stringEscape(osc: Bool), skipOne }
    private var state = State.ground
    private var csi: [UInt8] = []
    private var string: [UInt8] = []
    private var utf8: [UInt8] = []

    init(cols: Int, rows: Int) {
        self.cols = max(2, cols)
        self.rows = max(1, rows)
        bottom = self.rows - 1
        lines = []
        lines = (0..<self.rows).map { _ in blankLine() }
    }

    // MARK: Ввод

    func feed(_ bytes: some Sequence<UInt8>) {
        for byte in bytes { consume(byte) }
    }

    private func consume(_ b: UInt8) {
        switch state {
        case .ground:
            if !utf8.isEmpty || b >= 0x80 { decode(b) } else if b < 0x20 || b == 0x7F { control(b) } else { put(Unicode.Scalar(b)) }
        case .escape:
            escape(b)
        case .charset(let g0):
            if g0 { lineDrawing = b == UInt8(ascii: "0") }
            state = .ground
        case .skipOne:
            state = .ground
        case .csi:
            switch b {
            case 0x40...0x7E: state = .ground; runCSI(final: b); csi = []
            case 0x20...0x3F: if csi.count < 256 { csi.append(b) }
            case 0x1B: csi = []; state = .escape
            case 0x18, 0x1A: csi = []; state = .ground
            default: control(b)
            }
        case .string(let osc):
            if b == 0x07 { finishString(osc) } else if b == 0x1B { state = .stringEscape(osc: osc) } else if string.count < 4096 { string.append(b) }
        case .stringEscape(let osc):
            finishString(osc)
            if b != UInt8(ascii: "\\") { state = .escape; escape(b) }
        }
    }

    private func decode(_ b: UInt8) {
        if !utf8.isEmpty, b & 0xC0 != 0x80 {
            // Последовательность оборвалась, байт начинает новую.
            utf8 = []
            put("\u{FFFD}")
            consume(b)
            return
        }
        utf8.append(b)
        let need = switch utf8[0] {
        case 0xC2...0xDF: 2
        case 0xE0...0xEF: 3
        case 0xF0...0xF4: 4
        default: 1
        }
        guard utf8.count >= need else { return }
        let scalar = String(decoding: utf8, as: UTF8.self).unicodeScalars.first ?? "\u{FFFD}"
        utf8 = []
        put(scalar)
    }

    private func control(_ b: UInt8) {
        switch b {
        case 0x08: col = max(0, col - 1); wrapPending = false
        case 0x09: col = min(cols - 1, (col / 8 + 1) * 8); wrapPending = false
        case 0x0A, 0x0B, 0x0C: lineFeed()
        case 0x0D: col = 0; wrapPending = false
        case 0x1B: state = .escape
        default: break
        }
    }

    private func escape(_ b: UInt8) {
        state = .ground
        switch UnicodeScalar(b) {
        case "[": state = .csi; csi = []
        case "]": state = .string(osc: true); string = []
        case "P", "X", "^", "_": state = .string(osc: false); string = []
        case "(": state = .charset(true)
        case ")", "*", "+": state = .charset(false)
        case "#", "%", " ": state = .skipOne
        case "7": saved = (row, col, style)
        case "8": restoreCursor()
        case "D": lineFeed()
        case "E": col = 0; lineFeed()
        case "M":
            wrapPending = false
            if row == top { scrollDown(1) } else { row = max(0, row - 1) }
        case "c": reset()
        case "\u{1B}": state = .escape
        default: break
        }
    }

    private func finishString(_ osc: Bool) {
        state = .ground
        let text = String(decoding: string, as: UTF8.self)
        string = []
        guard osc else { return }
        // Программа спрашивает цвета, чтобы подобрать тему.
        if text == "11;?" { reply("\u{1B}]11;rgb:1212/1414/1616\u{1B}\\") }
        if text == "10;?" { reply("\u{1B}]10;rgb:e4e4/e6e6/e8e8\u{1B}\\") }
    }

    // MARK: Символы

    private static let drawing: [Character] = Array("◆▒␉␌␍␊°±␤␋┘┐┌└┼⎺⎻─⎼⎽├┤┴┬│≤≥π≠£·")

    private func put(_ input: Unicode.Scalar) {
        var scalar = input
        if lineDrawing, (0x60...0x7E).contains(scalar.value) {
            scalar = Self.drawing[Int(scalar.value - 0x60)].unicodeScalars.first!
        }
        if joins(scalar) { return }
        let width = Self.width(scalar)
        if wrapPending || (width == 2 && col == cols - 1) {
            if autowrap { col = 0; lineFeed() }
            wrapPending = false
        }
        if width == 2, col + 1 >= cols { return }
        clearWide(row, col)
        if width == 2 { clearWide(row, col + 1) }
        lines[row][col] = TermCell(text: Character(scalar), style: style, width: UInt8(width))
        if width == 2 { lines[row][col + 1] = TermCell(text: " ", style: style, width: 0) }
        advance(width)
        lastText = scalar
    }

    private func advance(_ width: Int) {
        if col + width >= cols { col = cols - 1; wrapPending = true } else { col += width }
    }

    /// Комбинируемые знаки, вариации и склейки эмодзи дописываются к предыдущей ячейке.
    private func joins(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.value >= 0x300 else { return false }
        var c = wrapPending ? col : col - 1
        guard c >= 0 else { return Self.isZeroWidth(scalar) }
        if lines[row][c].width == 0 { c -= 1 }
        guard c >= 0 else { return Self.isZeroWidth(scalar) }
        let previous = lines[row][c].text
        let afterJoiner = previous.unicodeScalars.last?.value == 0x200D
        let skinTone = (0x1F3FB...0x1F3FF).contains(scalar.value) && previous.unicodeScalars.first?.properties.isEmojiModifierBase == true
        guard Self.isZeroWidth(scalar) || afterJoiner || skinTone else { return false }
        var text = String(previous)
        text.unicodeScalars.append(scalar)
        if text.count == 1 { lines[row][c].text = Character(text) }
        // Знак U+FE0F превращает текстовый символ в цветной эмодзи шириной две ячейки.
        if scalar.value == 0xFE0F, lines[row][c].width == 1, c + 1 < cols, !wrapPending,
           previous.unicodeScalars.first?.properties.isEmoji == true, previous.unicodeScalars.first!.value > 0x7F {
            lines[row][c].width = 2
            lines[row][c + 1] = TermCell(text: " ", style: lines[row][c].style, width: 0)
            advance(1)
        }
        return true
    }

    /// Если затираем половину широкого символа, вторую половину тоже чистим.
    private func clearWide(_ r: Int, _ c: Int) {
        guard c < cols else { return }
        if lines[r][c].width == 0, c > 0 { lines[r][c - 1] = TermCell(style: lines[r][c - 1].style) }
        if lines[r][c].width == 2, c + 1 < cols { lines[r][c + 1] = TermCell(style: lines[r][c + 1].style) }
    }

    static func isZeroWidth(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: true
        default: false
        }
    }

    static func width(_ s: Unicode.Scalar) -> Int {
        let v = s.value
        if v < 0x1100 { return 1 }
        switch v {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF,
             0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x3FFFD:
            return 2
        default:
            return s.properties.isEmojiPresentation ? 2 : 1
        }
    }

    // MARK: Прокрутка и очистка

    private func blankLine() -> [TermCell] { Array(repeating: blank, count: cols) }

    private var blank: TermCell {
        var s = TermStyle()
        s.bg = style.bg
        return TermCell(style: s)
    }

    private func lineFeed() {
        wrapPending = false
        if row == bottom { scrollUp(1) } else if row < rows - 1 { row += 1 }
    }

    private func scrollUp(_ n: Int) {
        for _ in 0..<min(n, bottom - top + 1) {
            let line = lines.remove(at: top)
            if top == 0, !isAlternate {
                scrollback.append(line)
                if scrollback.count > Self.scrollbackLimit + 500 { scrollback.removeFirst(500) }
            }
            lines.insert(blankLine(), at: bottom)
        }
    }

    private func scrollDown(_ n: Int) {
        for _ in 0..<min(n, bottom - top + 1) {
            lines.remove(at: bottom)
            lines.insert(blankLine(), at: top)
        }
    }

    private func erase(_ r: Int, _ range: Range<Int>) {
        let range = range.clamped(to: 0..<cols)
        guard !range.isEmpty else { return }
        clearWide(r, range.lowerBound)
        clearWide(r, range.upperBound - 1)
        for c in range { lines[r][c] = blank }
    }

    private func restoreCursor() {
        row = min(saved.row, rows - 1)
        col = min(saved.col, cols - 1)
        style = saved.style
        wrapPending = false
    }

    private func reset() {
        style = TermStyle()
        lines = (0..<rows).map { _ in blankLine() }
        row = 0; col = 0; top = 0; bottom = rows - 1
        wrapPending = false; autowrap = true; lineDrawing = false; cursorVisible = true
        applicationCursor = false; bracketedPaste = false; focusReporting = false
        mouseTracking = false; mouseSGR = false; synchronized = false; isAlternate = false
    }

    func resize(cols newCols: Int, rows newRows: Int) {
        let newCols = max(2, newCols), newRows = max(1, newRows)
        guard newCols != cols || newRows != rows else { return }
        func fit(_ line: [TermCell]) -> [TermCell] {
            if line.count < newCols { return line + Array(repeating: TermCell(), count: newCols - line.count) }
            var cut = Array(line.prefix(newCols))
            if cut[newCols - 1].width == 2 { cut[newCols - 1] = TermCell() }
            return cut
        }
        func fitRows(_ grid: [[TermCell]], cursor: inout Int, keepHistory: Bool) -> [[TermCell]] {
            var grid = grid
            while grid.count > newRows {
                if cursor < grid.count - 1 { grid.removeLast() } else {
                    let line = grid.removeFirst()
                    if keepHistory { scrollback.append(line) }
                    cursor -= 1
                }
            }
            while grid.count < newRows { grid.append(Array(repeating: TermCell(), count: newCols)) }
            return grid.map(fit)
        }
        lines = fitRows(lines, cursor: &row, keepHistory: !isAlternate)
        if isAlternate {
            mainLines = fitRows(mainLines, cursor: &mainCursor.row, keepHistory: true)
            mainCursor.col = min(mainCursor.col, newCols - 1)
        }
        cols = newCols
        rows = newRows
        row = min(max(0, row), rows - 1)
        col = min(col, cols - 1)
        top = 0
        bottom = rows - 1
        wrapPending = false
    }

    // MARK: CSI

    private func runCSI(final: UInt8) {
        var body = csi
        var prefix: UInt8 = 0
        if let first = body.first, (0x3C...0x3F).contains(first) { prefix = first; body.removeFirst() }
        var suffix: UInt8 = 0
        while let last = body.last, (0x20...0x2F).contains(last) { suffix = last; body.removeLast() }
        let groups = String(decoding: body, as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false).map { group in
            group.split(separator: ":", omittingEmptySubsequences: false).map { min(Int($0) ?? 0, 65535) }
        }
        let p = groups.map { $0.first ?? 0 }
        func arg(_ i: Int, _ fallback: Int = 1) -> Int { i < p.count && p[i] > 0 ? p[i] : fallback }
        let command = UnicodeScalar(final)

        if prefix == UInt8(ascii: "?") {
            switch (command, suffix) {
            case ("h", 0): p.forEach { setMode($0, true) }
            case ("l", 0): p.forEach { setMode($0, false) }
            case ("p", UInt8(ascii: "$")): reply("\u{1B}[?\(arg(0, 0));\(modeState(arg(0, 0)))$y")
            default: break
            }
            return
        }
        if prefix == UInt8(ascii: ">") {
            if command == "c" { reply("\u{1B}[>0;10;1c") }
            return
        }
        guard prefix == 0, suffix == 0 else { return }

        switch command {
        case "A": move(max(row >= top ? top : 0, row - arg(0)), col)
        case "B", "e": move(min(row <= bottom ? bottom : rows - 1, row + arg(0)), col)
        case "C", "a": move(row, col + arg(0))
        case "D": move(row, col - arg(0))
        case "E": move(min(row <= bottom ? bottom : rows - 1, row + arg(0)), 0)
        case "F": move(max(row >= top ? top : 0, row - arg(0)), 0)
        case "G", "`": move(row, arg(0) - 1)
        case "d": move(arg(0) - 1, col)
        case "H", "f": move(arg(0) - 1, arg(1) - 1)
        case "J":
            switch arg(0, 0) {
            case 0: erase(row, col..<cols); for r in (row + 1)..<max(rows, row + 1) { erase(r, 0..<cols) }
            case 1: erase(row, 0..<(col + 1)); for r in 0..<row { erase(r, 0..<cols) }
            case 2: for r in 0..<rows { erase(r, 0..<cols) }
            case 3: scrollback = []
            default: break
            }
            wrapPending = false
        case "K":
            switch arg(0, 0) {
            case 0: erase(row, col..<cols)
            case 1: erase(row, 0..<(col + 1))
            default: erase(row, 0..<cols)
            }
            wrapPending = false
        case "X": erase(row, col..<min(cols, col + arg(0)))
        case "P":
            let n = min(arg(0), cols - col)
            clearWide(row, col)
            lines[row].removeSubrange(col..<(col + n))
            lines[row] += Array(repeating: blank, count: n)
            wrapPending = false
        case "@":
            let n = min(arg(0), cols - col)
            clearWide(row, col)
            lines[row].insert(contentsOf: Array(repeating: blank, count: n), at: col)
            lines[row].removeLast(n)
            if lines[row][cols - 1].width == 2 { lines[row][cols - 1] = blank }
            wrapPending = false
        case "L", "M":
            guard (top...bottom).contains(row) else { break }
            let oldTop = top, history = isAlternate
            top = row
            // Удаление строк не должно попадать в историю.
            isAlternate = true
            if command == "L" { scrollDown(arg(0)) } else { scrollUp(arg(0)) }
            isAlternate = history
            top = oldTop
            col = 0
            wrapPending = false
        case "S": scrollUp(arg(0))
        case "T": scrollDown(arg(0))
        case "b": if let lastText { for _ in 0..<min(arg(0), cols * rows) { put(lastText) } }
        case "r":
            let t = arg(0) - 1, b = min(arg(1, rows), rows) - 1
            if t < b { top = t; bottom = b; move(0, 0) }
        case "s": saved = (row, col, style)
        case "u": restoreCursor()
        case "m": setStyle(groups)
        case "n":
            if arg(0, 0) == 6 { reply("\u{1B}[\(row + 1);\(col + 1)R") } else if arg(0, 0) == 5 { reply("\u{1B}[0n") }
        case "c": reply("\u{1B}[?62;22c")
        case "t": if arg(0, 0) == 18 { reply("\u{1B}[8;\(rows);\(cols)t") }
        default: break
        }
    }

    private func move(_ r: Int, _ c: Int) {
        row = min(max(0, r), rows - 1)
        col = min(max(0, c), cols - 1)
        wrapPending = false
    }

    private func setMode(_ mode: Int, _ on: Bool) {
        switch mode {
        case 1: applicationCursor = on
        case 7: autowrap = on
        case 25: cursorVisible = on
        case 1000, 1002, 1003: mouseTracking = on
        case 1004: focusReporting = on
        case 1006: mouseSGR = on
        case 2004: bracketedPaste = on
        case 2026: synchronized = on
        case 47, 1047, 1049:
            guard on != isAlternate else { return }
            if on {
                mainLines = lines
                mainCursor = (row, col)
                lines = (0..<rows).map { _ in blankLine() }
            } else {
                lines = mainLines
                mainLines = []
                (row, col) = mainCursor
            }
            isAlternate = on
            top = 0
            bottom = rows - 1
            wrapPending = false
        default: break
        }
    }

    private func modeState(_ mode: Int) -> Int {
        let on: Bool? = switch mode {
        case 1: applicationCursor
        case 7: autowrap
        case 25: cursorVisible
        case 1004: focusReporting
        case 1006: mouseSGR
        case 1049: isAlternate
        case 2004: bracketedPaste
        case 2026: synchronized
        default: nil
        }
        return on.map { $0 ? 1 : 2 } ?? 0
    }

    private func setStyle(_ groups: [[Int]]) {
        if groups.isEmpty { style = TermStyle(); return }
        var i = 0
        while i < groups.count {
            let g = groups[i]
            let code = g.first ?? 0
            switch code {
            case 0: style = TermStyle()
            case 1: style.bold = true
            case 2: style.dim = true
            case 3: style.italic = true
            case 4: style.underline = g.count < 2 || g[1] != 0
            case 7: style.inverse = true
            case 8: style.hidden = true
            case 9: style.strike = true
            case 21: style.underline = true
            case 22: style.bold = false; style.dim = false
            case 23: style.italic = false
            case 24: style.underline = false
            case 27: style.inverse = false
            case 28: style.hidden = false
            case 29: style.strike = false
            case 30...37: style.fg = .indexed(UInt8(code - 30))
            case 39: style.fg = .standard
            case 40...47: style.bg = .indexed(UInt8(code - 40))
            case 49: style.bg = .standard
            case 90...97: style.fg = .indexed(UInt8(code - 82))
            case 100...107: style.bg = .indexed(UInt8(code - 92))
            case 38, 48, 58:
                var color: TermColor?
                if g.count > 1 {
                    // Форма через двоеточие: 38:2::r:g:b или 38:5:n.
                    if g[1] == 5, g.count > 2 { color = .indexed(UInt8(clamping: g[2])) }
                    if g[1] == 2, g.count >= 5 { color = rgb(Array(g.suffix(3))) }
                } else if i + 1 < groups.count {
                    let kind = groups[i + 1].first ?? 0
                    if kind == 5, i + 2 < groups.count {
                        color = .indexed(UInt8(clamping: groups[i + 2].first ?? 0))
                        i += 2
                    } else if kind == 2, i + 4 < groups.count {
                        color = rgb((2...4).map { groups[i + $0].first ?? 0 })
                        i += 4
                    }
                }
                if let color {
                    if code == 38 { style.fg = color } else if code == 48 { style.bg = color }
                }
            default: break
            }
            i += 1
        }
    }

    private func rgb(_ v: [Int]) -> TermColor { .rgb(UInt8(clamping: v[0]), UInt8(clamping: v[1]), UInt8(clamping: v[2])) }

    // MARK: Текст

    /// Строка с учётом истории: сначала прокрученные, затем экран.
    func line(_ index: Int) -> [TermCell] {
        index < scrollback.count ? scrollback[index] : lines[index - scrollback.count]
    }

    var totalLines: Int { scrollback.count + rows }

    static func text(_ cells: some Sequence<TermCell>) -> String {
        var s = ""
        for cell in cells where cell.width > 0 { s.append(cell.text) }
        while s.last == " " { s.removeLast() }
        return s
    }
}
