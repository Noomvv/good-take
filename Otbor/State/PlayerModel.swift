import AVFoundation
import Observation

@MainActor @Observable
final class PlayerModel {
    @ObservationIgnored let player = AVPlayer()
    private(set) var time: Double = 0
    private(set) var rate: Float = 0
    private(set) var url: URL?

    /// Где кончается картинка. Звук бывает длиннее, но дальше смотреть и отмечать нечего, поэтому клип останавливается здесь.
    @ObservationIgnored var end: Double? { didSet { if end != oldValue { limit() } } }

    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var seekTarget: Double?
    @ObservationIgnored private var isSeeking = false

    init() {
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, !self.isSeeking, t.isNumeric else { return }
                self.time = min(t.seconds, self.end ?? .infinity)
            }
        }
        rateObservation = player.observe(\.rate) { [weak self] player, _ in
            let rate = player.rate
            Task { @MainActor in self?.rate = rate }
        }
    }

    deinit {
        if let observer { player.removeTimeObserver(observer) }
    }

    var isPlaying: Bool { rate != 0 }

    func load(_ url: URL?, autoplay: Bool) {
        guard url != self.url else { return }
        self.url = url
        player.pause()
        seekTarget = nil
        isSeeking = false
        time = 0
        guard let url else { player.replaceCurrentItem(with: nil); return }
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        limit()
        if autoplay { player.play() }
    }

    private func limit() {
        guard let item = player.currentItem else { return }
        guard let end, end > 0 else { item.forwardPlaybackEndTime = .invalid; return }
        item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 240_000)
        // Длину узнали, когда звук уже ушёл дальше картинки.
        if player.currentTime().seconds > end { player.pause(); seek(end) }
    }

    func toggle(duration: Double) {
        if isPlaying { player.pause() } else { play(1, duration: duration) }
    }

    func pause() { player.pause() }

    /// J и L: каждое нажатие в ту же сторону удваивает скорость.
    func shuttle(_ direction: Float, duration: Double) {
        let next = rate * direction > 0 ? min(abs(rate) * 2, 8) : 1
        play(next * direction, duration: duration)
    }

    private func play(_ rate: Float, duration: Double) {
        guard player.currentItem != nil else { return }
        if rate > 0, duration > 0, time >= duration - 0.05 { seek(0) }
        player.rate = rate
    }

    func step(_ frames: Int, frameSeconds: Double, duration: Double) {
        player.pause()
        let base = Timecode.visibleFrame(seekTarget ?? time, frameSeconds: frameSeconds, duration: duration)
        seek(min(max(0, base + Double(frames) * frameSeconds), max(0, duration - frameSeconds)))
    }

    /// Точная перемотка. Пока идёт одна, запоминается только последняя цель, поэтому перетаскивание не копит очередь.
    func seek(_ seconds: Double) {
        time = seconds
        seekTarget = seconds
        guard !isSeeking else { return }
        runSeek()
    }

    private func runSeek() {
        guard let target = seekTarget, let item = player.currentItem else { seekTarget = nil; return }
        isSeeking = true
        // 240000 делится на все обычные частоты, поэтому начало кадра не округляется к предыдущему.
        let position = CMTime(seconds: target, preferredTimescale: 240_000)
        player.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.isSeeking = false
                if self.seekTarget == target { self.seekTarget = nil } else { self.runSeek() }
            }
        }
    }
}
