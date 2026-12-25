import AppKit

/// Рисует экран терминала и передаёт программе клавиатуру, мышь и вставку.
final class TerminalView: NSView, NSTextInputClient {
    private(set) var screen = TerminalScreen(cols: 80, rows: 24)
    var send: ([UInt8]) -> Void = { _ in }
    var onResize: (Int, Int) -> Void = { _, _ in }

    private let font = NSFont(name: "Menlo", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
    private let boldFont = NSFont(name: "Menlo-Bold", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .bold)
    private lazy var italicFont = NSFont(name: "Menlo-Italic", size: 12) ?? font
    private let cell: CGSize
    private let baseline: CGFloat
    private let inset: CGFloat = 10

    /// На сколько строк отлистали вверх от конца.
    private var scrollOffset = 0
    private var scrollRemainder: CGFloat = 0
    private var marked = ""
    private var syncTimer: Timer?

    private struct Point: Comparable {
        var line: Int, col: Int
        static func < (a: Point, b: Point) -> Bool { (a.line, a.col) < (b.line, b.col) }
    }
    private var selection: (from: Point, to: Point)?

    static let background = NSColor(srgbRed: 0x0C / 255, green: 0x0B / 255, blue: 0x0B / 255, alpha: 1)
    private static let foreground = NSColor(srgbRed: 0xE4 / 255, green: 0xE6 / 255, blue: 0xE8 / 255, alpha: 1)

    private static let palette: [NSColor] = {
        func c(_ r: Int, _ g: Int, _ b: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        }
        var p = [
            c(0x2A, 0x2D, 0x31), c(0xE8, 0x6F, 0x5E), c(0x6C, 0xC4, 0x95), c(0xEB, 0xB8, 0x57),
            c(0x6F, 0xA8, 0xE8), c(0xC5, 0x8B, 0xE0), c(0x63, 0xC2, 0xC9), c(0xD3, 0xD6, 0xDA),
            c(0x7A, 0x80, 0x88), c(0xF5, 0x8D, 0x7E), c(0x8B, 0xD9, 0xAE), c(0xF5, 0xCD, 0x7E),
            c(0x92, 0xBF, 0xF2), c(0xD7, 0xA9, 0xEC), c(0x88, 0xD7, 0xDD), c(0xFF, 0xFF, 0xFF),
        ]
        let steps = [0, 95, 135, 175, 215, 255]
        for r in steps { for g in steps { for b in steps { p.append(c(r, g, b)) } } }
        for i in 0..<24 { p.append(c(8 + i * 10, 8 + i * 10, 8 + i * 10)) }
        return p
    }()

    override init(frame: NSRect) {
        let layout = NSLayoutManager()
        let advance = font.advancement(forGlyph: font.glyph(withName: "M")).width
        cell = CGSize(width: advance, height: layout.defaultLineHeight(for: font).rounded(.up))
        baseline = -font.descender
        super.init(frame: frame)
        wantsLayer = true
        attach(screen)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func attach(_ screen: TerminalScreen) {
        screen.reply = { [weak self] in self?.send(Array($0.utf8)) }
    }

    func resetScreen() {
        screen = TerminalScreen(cols: grid.cols, rows: grid.rows)
        attach(screen)
        scrollOffset = 0
        selection = nil
        needsDisplay = true
    }

    func feed(_ bytes: [UInt8]) {
        let before = screen.totalLines
        screen.feed(bytes)
        // Если пользователь отлистал вверх, держим то же место.
        if scrollOffset > 0 { scrollOffset += screen.totalLines - before }
        clampScroll()
        if screen.synchronized {
            // Программа рисует кадр целиком: ждём его конца, но не дольше 0,15 с.
            if syncTimer == nil {
                syncTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
                    self?.syncTimer = nil
                    self?.needsDisplay = true
                }
            }
        } else {
            syncTimer?.invalidate()
            syncTimer = nil
            needsDisplay = true
        }
    }

    // MARK: Размер

    override var isFlipped: Bool { true }
    /// Фон прозрачный, под терминалом видно стекло панели.
    override var isOpaque: Bool { false }

    var grid: (cols: Int, rows: Int) {
        (max(20, Int((bounds.width - inset * 2) / cell.width)), max(4, Int((bounds.height - inset * 2) / cell.height)))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard newSize.width > 100, newSize.height > 40 else { return }
        let g = grid
        if g.cols != screen.cols || g.rows != screen.rows {
            screen.resize(cols: g.cols, rows: g.rows)
            selection = nil
            clampScroll()
            onResize(g.cols, g.rows)
        }
        needsDisplay = true
    }

    private func clampScroll() {
        scrollOffset = min(max(0, scrollOffset), screen.scrollback.count)
    }

    private var firstLine: Int { screen.scrollback.count - scrollOffset }

    // MARK: Рисование

    private func color(_ c: TermColor, _ fallback: NSColor, bright: Bool = false) -> NSColor {
        switch c {
        case .standard: fallback
        case .indexed(let i): Self.palette[bright && i < 8 ? Int(i) + 8 : Int(i)]
        case .rgb(let r, let g, let b): NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        }
    }

    private func colors(_ s: TermStyle) -> (fg: NSColor, bg: NSColor?) {
        var fg = color(s.fg, Self.foreground, bright: s.bold)
        var bg: NSColor? = s.bg == .standard ? nil : color(s.bg, Self.background)
        if s.inverse { (fg, bg) = (bg ?? Self.background, fg) }
        if s.dim { fg = fg.withAlphaComponent(0.6) }
        return (fg, bg)
    }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        let focused = window?.firstResponder === self
        for r in 0..<screen.rows {
            let index = firstLine + r
            guard index >= 0, index < screen.totalLines else { continue }
            let y = inset + CGFloat(r) * cell.height
            drawLine(screen.line(index), index: index, y: y, context)
        }

        if screen.cursorVisible, scrollOffset == 0 {
            let rect = CGRect(x: inset + CGFloat(screen.col) * cell.width, y: inset + CGFloat(screen.row) * cell.height, width: cell.width, height: cell.height)
            Self.foreground.withAlphaComponent(focused ? 0.75 : 0.35).set()
            if focused { rect.fill(using: .sourceOver) } else { NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke() }
        }
        if !marked.isEmpty {
            let origin = CGPoint(x: inset + CGFloat(screen.col) * cell.width, y: inset + CGFloat(screen.row) * cell.height)
            (marked as NSString).draw(at: origin, withAttributes: [
                .font: font, .foregroundColor: Self.background, .backgroundColor: Self.foreground,
            ])
        }
    }

    private func drawLine(_ cells: [TermCell], index: Int, y: CGFloat, _ context: CGContext) {
        // Фон и выделение
        var c = 0
        while c < cells.count {
            let style = cells[c].style
            var end = c + 1
            while end < cells.count, cells[end].style == style { end += 1 }
            if let bg = colors(style).bg {
                bg.setFill()
                rect(c, end, y).fill()
            }
            c = end
        }
        if let range = selectedColumns(line: index, count: cells.count) {
            NSColor(srgbRed: 0.35, green: 0.48, blue: 0.62, alpha: 0.55).setFill()
            rect(range.lowerBound, range.upperBound, y).fill(using: .sourceOver)
        }

        // Обычные буквы рисуем пачками, остальное по одной ячейке, чтобы сетка не съезжала.
        c = 0
        while c < cells.count {
            let first = cells[c]
            if first.width == 0 || (first.text == " " && !first.style.underline && !first.style.strike) || first.style.hidden { c += 1; continue }
            var text = String(first.text)
            var end = c + Int(first.width)
            if Self.isPlain(first.text) {
                while end < cells.count, cells[end].style == first.style, cells[end].width == 1, Self.isPlain(cells[end].text) {
                    text.append(cells[end].text)
                    end += 1
                }
            }
            let style = first.style
            var attributes: [NSAttributedString.Key: Any] = [
                .font: style.bold ? boldFont : style.italic ? italicFont : font,
                .foregroundColor: colors(style).fg,
                .ligature: 0,
            ]
            if style.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            let x = inset + CGFloat(c) * cell.width
            context.textPosition = CGPoint(x: x, y: y + cell.height - baseline)
            CTLineDraw(line, context)
            if style.strike {
                colors(style).fg.setFill()
                CGRect(x: x, y: y + cell.height * 0.55, width: CGFloat(end - c) * cell.width, height: 1).fill()
            }
            c = max(end, c + 1)
        }
    }

    private static func isPlain(_ c: Character) -> Bool {
        let scalars = c.unicodeScalars
        guard scalars.count == 1, let v = scalars.first?.value else { return false }
        return (0x20..<0x7F).contains(v) || (0xA1...0x17F).contains(v) || (0x400...0x45F).contains(v)
    }

    private func rect(_ from: Int, _ to: Int, _ y: CGFloat) -> CGRect {
        CGRect(x: inset + CGFloat(from) * cell.width, y: y, width: CGFloat(to - from) * cell.width, height: cell.height)
    }

    // MARK: Клавиатура

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        if screen.focusReporting { send(Array("\u{1B}[I".utf8)) }
        return true
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        if screen.focusReporting { send(Array("\u{1B}[O".utf8)) }
        return true
    }

    private func type(_ text: String) {
        scrollOffset = 0
        selection = nil
        needsDisplay = true
        send(Array(text.utf8))
    }

    /// Латинская буква по положению клавиши: Ctrl+C должен работать и в русской раскладке.
    private static let latin: [UInt16: Character] = [
        0: "a", 11: "b", 8: "c", 2: "d", 14: "e", 3: "f", 5: "g", 4: "h", 34: "i", 38: "j", 40: "k", 37: "l", 46: "m",
        45: "n", 31: "o", 35: "p", 12: "q", 15: "r", 1: "s", 17: "t", 32: "u", 9: "v", 13: "w", 7: "x", 16: "y", 6: "z",
        33: "[", 30: "]", 42: "\\", 49: "@", 27: "_",
    ]

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])
        if flags.contains(.command) { super.keyDown(with: event); return }
        let modifier = 1 + (flags.contains(.shift) ? 1 : 0) + (flags.contains(.option) ? 2 : 0) + (flags.contains(.control) ? 4 : 0)

        func arrow(_ letter: String) {
            if modifier > 1 { type("\u{1B}[1;\(modifier)\(letter)") } else { type((screen.applicationCursor ? "\u{1B}O" : "\u{1B}[") + letter) }
        }
        func tilde(_ code: Int) { type(modifier > 1 ? "\u{1B}[\(code);\(modifier)~" : "\u{1B}[\(code)~") }

        if marked.isEmpty {
            switch event.keyCode {
            // Shift+Enter и Option+Enter: новая строка в поле ввода Claude Code.
            case 36, 76: type(flags.contains(.shift) || flags.contains(.option) ? "\u{1B}\r" : "\r"); return
            case 48: type(flags.contains(.shift) ? "\u{1B}[Z" : "\t"); return
            case 51: type(flags.contains(.option) ? "\u{1B}\u{7F}" : "\u{7F}"); return
            case 53: type("\u{1B}"); return
            case 123: if flags == .option { type("\u{1B}b") } else { arrow("D") }; return
            case 124: if flags == .option { type("\u{1B}f") } else { arrow("C") }; return
            case 125: arrow("B"); return
            case 126: arrow("A"); return
            case 115: arrow("H"); return
            case 119: arrow("F"); return
            case 116: tilde(5); return
            case 121: tilde(6); return
            case 117: tilde(3); return
            default: break
            }
            if flags.contains(.control), let letter = Self.latin[event.keyCode], let ascii = letter.asciiValue {
                scrollOffset = 0
                send([ascii & 0x1F])
                return
            }
        }
        interpretKeyEvents([event])
    }

    // Не даём AppKit пищать на команды, которых здесь нет.
    override func doCommand(by selector: Selector) {}

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.intersection([.shift, .control, .option, .command]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.keyCode {
        case 8: copy(nil); return true
        case 9: paste(nil); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: NSTextInputClient

    private func plain(_ value: Any) -> String { (value as? NSAttributedString)?.string ?? value as? String ?? "" }

    func insertText(_ string: Any, replacementRange: NSRange) {
        marked = ""
        let text = plain(string)
        if !text.isEmpty { type(text) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = plain(string)
        needsDisplay = true
    }

    func unmarkText() { marked = ""; needsDisplay = true }
    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count) }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let local = rect(screen.col, screen.col + 1, inset + CGFloat(screen.row) * cell.height)
        return window?.convertToScreen(convert(local, to: nil)) ?? .zero
    }

    // MARK: Вставка, копирование, перетаскивание

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        insertPaste(text)
    }

    private func insertPaste(_ text: String) {
        // Управляющие коды из буфера могли бы закрыть вставку раньше времени и выполниться как ввод.
        var clean = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r")
        clean = String(String.UnicodeScalarView(clean.unicodeScalars.filter { ($0.value >= 0x20 && $0.value != 0x7F && !(0x80...0x9F).contains($0.value)) || $0 == "\r" || $0 == "\t" }))
        type(screen.bracketedPaste ? "\u{1B}[200~\(clean)\u{1B}[201~" : clean)
    }

    @objc func copy(_ sender: Any?) {
        guard let selection else { return }
        let from = min(selection.from, selection.to), to = max(selection.from, selection.to)
        let text = (from.line...to.line).compactMap { index -> String? in
            guard index < screen.totalLines else { return nil }
            let cells = screen.line(index)
            guard let range = selectedColumns(line: index, count: cells.count) else { return "" }
            return TerminalScreen.text(cells[range])
        }.joined(separator: "\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        insertPaste(urls.map { "'" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ") + " ")
        window?.makeFirstResponder(self)
        return true
    }

    // MARK: Мышь

    private func selectedColumns(line: Int, count: Int) -> Range<Int>? {
        guard let selection, selection.from != selection.to else { return nil }
        let from = min(selection.from, selection.to), to = max(selection.from, selection.to)
        guard line >= from.line, line <= to.line else { return nil }
        let a = line == from.line ? min(from.col, count) : 0
        let b = line == to.line ? min(to.col, count) : count
        return a < b ? a..<b : nil
    }

    private func point(_ event: NSEvent) -> Point {
        let p = convert(event.locationInWindow, from: nil)
        let r = min(max(0, Int((p.y - inset) / cell.height)), screen.rows - 1)
        let c = min(max(0, Int(((p.x - inset) / cell.width).rounded())), screen.cols)
        return Point(line: firstLine + r, col: c)
    }

    private func reportMouse(_ button: Int, _ event: NSEvent, down: Bool) {
        guard screen.mouseSGR else { return }
        let p = convert(event.locationInWindow, from: nil)
        let c = min(max(0, Int((p.x - inset) / cell.width)), screen.cols - 1) + 1
        let r = min(max(0, Int((p.y - inset) / cell.height)), screen.rows - 1) + 1
        send(Array("\u{1B}[<\(button);\(c);\(r)\(down ? "M" : "m")".utf8))
    }

    /// С нажатым Option мышь всегда выделяет текст, даже если программа следит за мышью.
    private func programWantsMouse(_ event: NSEvent) -> Bool {
        screen.mouseTracking && !event.modifierFlags.contains(.option)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if programWantsMouse(event) { reportMouse(0, event, down: true); return }
        let p = point(event)
        selection = (p, p)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if programWantsMouse(event) { reportMouse(32, event, down: true); return }
        guard let from = selection?.from else { return }
        selection = (from, point(event))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if programWantsMouse(event) { reportMouse(0, event, down: false) }
    }

    override func scrollWheel(with event: NSEvent) {
        scrollRemainder += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / cell.height : event.scrollingDeltaY * 3
        let steps = Int(scrollRemainder)
        guard steps != 0 else { return }
        scrollRemainder -= CGFloat(steps)
        if screen.mouseTracking {
            for _ in 0..<min(abs(steps), 10) { reportMouse(steps > 0 ? 64 : 65, event, down: true) }
        } else if screen.isAlternate {
            for _ in 0..<min(abs(steps), 10) { send(Array((steps > 0 ? "\u{1B}[A" : "\u{1B}[B").utf8)) }
        } else {
            scrollOffset += steps
            clampScroll()
            needsDisplay = true
        }
    }
}
