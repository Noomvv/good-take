import AVFoundation
import SwiftUI
import Testing
@testable import Otbor

@MainActor @Suite(.serialized)
struct PlaybackTests {
    /// Отметка I не должна останавливать клип. Вид собран целиком, но на экран не выводится.
    @Test func markingKeepsPlaying() async throws {
        let t = try TempArchive([:])
        try await TestMovie.write(to: t.archive.url("1.mov"), seconds: 6, fps: 25)
        let library = Library(defaults: UserDefaults(suiteName: "local.otbor.tests.playback")!)
        defer { UserDefaults.standard.removePersistentDomain(forName: "local.otbor.tests.playback") }
        let player = PlayerModel()
        player.player.isMuted = true
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(library: library, player: player, claude: ClaudeSession(), showClaude: .constant(false), searching: .constant(false)))
        library.open(t.archive.root)
        library.start()
        for _ in 0..<300 where library.selected?.playable != true || player.time < 0.3 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(player.isPlaying)
        _ = KeyRouter.perform(34, [], library, player)
        let mark = try #require(library.markIn)
        try await Task.sleep(for: .milliseconds(900))
        print("PLAYBACK", mark, player.time, player.rate)
        #expect(player.isPlaying && player.time > mark + 0.5)
    }
}
