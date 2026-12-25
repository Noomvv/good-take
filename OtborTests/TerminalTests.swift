import Foundation
import Testing
@testable import Otbor

struct TerminalTests {
    private func screen(_ text: String, cols: Int = 10, rows: Int = 4) -> TerminalScreen {
        let s = TerminalScreen(cols: cols, rows: rows)
        s.feed(text.utf8)
        return s
    }
    private func rows(_ s: TerminalScreen) -> [String] { s.lines.map { TerminalScreen.text($0) } }

    @Test func wrapsAndScrolls() {
        let s = screen("0123456789ab\r\n1\r\n2\r\n3")
        #expect(rows(s) == ["ab", "1", "2", "3"])
        #expect(s.scrollback.map { TerminalScreen.text($0) } == ["0123456789"])
    }

    @Test func utf8SplitAcrossReads() {
        let s = TerminalScreen(cols: 10, rows: 2)
        for byte in "Привет 你".utf8 { s.feed([byte]) }
        #expect(rows(s)[0] == "Привет 你")
        #expect(s.col == 9)
    }

    @Test func cursorEraseAndRedraw() {
        // Так Claude Code перерисовывает блок: вверх, стереть строку, написать заново.
        let s = screen("one\r\ntwo\r\n\u{1B}[2A\u{1B}[2KONE\u{1B}[1B\u{1B}[G\u{1B}[0KTWO")
        #expect(rows(s) == ["ONE", "TWO", "", ""])
    }

    @Test func colors() {
        let s = screen("\u{1B}[1;38;2;1;2;3mA\u{1B}[0;48;5;200mB\u{1B}[mC\u{1B}[38:2::9:8:7mD")
        #expect(s.lines[0][0].style.fg == .rgb(1, 2, 3) && s.lines[0][0].style.bold)
        #expect(s.lines[0][1].style.bg == .indexed(200) && !s.lines[0][1].style.bold)
        #expect(s.lines[0][2].style == TermStyle())
        #expect(s.lines[0][3].style.fg == .rgb(9, 8, 7))
    }

    @Test func alternateScreenRestores() {
        let s = screen("shell\u{1B}[?1049h\u{1B}[Hfull\u{1B}[?1049l")
        #expect(rows(s)[0] == "shell" && s.col == 5)
    }

    @Test func scrollRegionAndLines() {
        let s = screen("a\r\nb\r\nc\r\nd\u{1B}[2;3r\u{1B}[3;1H\nX\u{1B}[r\u{1B}[1;1H\u{1B}[L")
        #expect(rows(s) == ["", "a", "c", "X"])
        #expect(s.scrollback.isEmpty)
    }

    @Test func repliesAndModes() {
        let s = TerminalScreen(cols: 10, rows: 4)
        var out = ""
        s.reply = { out += $0 }
        s.feed("ab\u{1B}[6n\u{1B}[?2026$p\u{1B}[?2004h\u{1B}[?2026h\u{1B}]0;title\u{7}".utf8)
        #expect(out == "\u{1B}[1;3R\u{1B}[?2026;2$y")
        #expect(s.bracketedPaste && s.synchronized && rows(s)[0] == "ab")
    }

    @Test func garbageAndResizeDoNotCrash() {
        var seed: UInt64 = 42
        func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed >> 33 }
        let s = TerminalScreen(cols: 20, rows: 6)
        let alphabet = Array("\u{1B}[]?;0123456789:ABCDEFGHJKLMPSTXrmhl@ du\r\n\t\u{8}я你👍🏽\u{200D}\u{FE0F}".utf8) + [0xFF, 0xC3]
        for i in 0..<60_000 {
            s.feed([alphabet[Int(next() % UInt64(alphabet.count))]])
            if i % 500 == 0 { s.resize(cols: Int(next() % 40), rows: Int(next() % 12)) }
        }
        #expect(s.lines.count == s.rows && s.lines.allSatisfy { $0.count == s.cols })
    }

    @MainActor @Test func ptyRunsCommand() async throws {
        var output: [UInt8] = []
        var ended = false
        let pty = PTY(command: ["/bin/sh", "-c", "tty -s && stty size; pwd; read x; echo got-$x"], environment: ["PATH": "/bin:/usr/bin"],
                      directory: "/usr", cols: 77, rows: 21, onData: { output += $0 }, onExit: { ended = true })
        pty?.write(Array("да\n".utf8))
        for _ in 0..<200 where !ended { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(50))
        let text = String(decoding: output, as: UTF8.self)
        #expect(ended && text.contains("21 77") && text.contains("/usr") && text.contains("got-да"))
    }
}
