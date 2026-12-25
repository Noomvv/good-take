import SwiftUI

struct Controls: View {
    var library: Library
    var player: PlayerModel
    var clip: Clip

    var body: some View {
        // В узком окне подписи сокращаются, но кнопки остаются на месте.
        ViewThatFits(in: .horizontal) {
            row(compact: false)
            row(compact: true)
        }
        .frame(height: 44)
    }

    private func row(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 14) {
            if clip.kind != .photo, clip.playable != false {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Timecode.string(player.time, frameSeconds: clip.frameSeconds))
                        .font(.system(size: 19, weight: .medium, design: .monospaced))
                    Text("из \(Timecode.string(clip.duration ?? 0, frameSeconds: clip.frameSeconds))")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.secondary)
                }
                .fixedSize()

                HStack(spacing: 0) {
                    transport("backward.fill", "Назад (J), ещё раз быстрее", active: player.rate < 0) { player.shuttle(-1, duration: clip.duration ?? 0) }
                    transport(player.isPlaying ? "pause.fill" : "play.fill", "Пуск и пауза (пробел, K)") { player.toggle(duration: clip.duration ?? 0) }
                    transport("forward.fill", "Вперёд (L), ещё раз быстрее", active: player.rate > 1) { player.shuttle(1, duration: clip.duration ?? 0) }
                    Text(abs(player.rate) > 1 ? "×\(Int(abs(player.rate)))" : "")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.mark).frame(width: 24)
                }

                HStack(spacing: 2) {
                    Button { library.setIn(player.time) } label: { HStack(spacing: 6) { if !compact { Text("Начало") }; KeyCap(key: "I", color: Theme.mark) } }
                        .buttonStyle(QuietButtonStyle(active: library.markIn != nil)).help("Начало отрезка").accessibilityLabel("Начало отрезка")
                    Button { library.setOut(player.time) } label: { HStack(spacing: 6) { if !compact { Text("Конец") }; KeyCap(key: "O", color: Theme.mark) } }
                        .buttonStyle(QuietButtonStyle(active: library.markOut != nil)).help("Конец отрезка").accessibilityLabel("Конец отрезка")
                }
                .disabled(!library.canMark)
                .fixedSize()
            }

            Spacer(minLength: 0)

            if clip.status != .new {
                Button { library.returnToNew() } label: {
                    if compact { Image(systemName: "arrow.uturn.backward") } else { Text("Вернуть в новые") }
                }
                .buttonStyle(QuietButtonStyle()).fixedSize().help("Вернуть в новые").accessibilityLabel("Вернуть в новые")
            }
            if clip.status != .rejected {
                Button { library.reject() } label: { HStack(spacing: 7) { Text("Брак"); KeyCap(key: "X", color: Theme.reject) } }
                    .buttonStyle(DecisionButtonStyle(color: Theme.reject)).fixedSize()
            }
            if library.hasMarks {
                Button { library.saveSegment(at: player.time) } label: { HStack(spacing: 7) { Text("Сохранить отрезок"); enter } }
                    .buttonStyle(DecisionButtonStyle(color: Theme.mark, filled: true)).fixedSize()
            } else {
                Button { library.approve() } label: { HStack(spacing: 7) { Text(approveTitle); enter } }
                    .buttonStyle(DecisionButtonStyle(color: Theme.approve, filled: true)).fixedSize()
            }
        }
    }

    private var enter: some View { KeyCap(key: "Enter", color: .black.opacity(0.65)) }

    private var approveTitle: String {
        if clip.status == .approved { return "Дальше" }
        if clip.segments.isEmpty { return clip.kind == .photo ? "Годится" : "Годен целиком" }
        return "Одобрить " + plural(clip.segments.count, "отрезок", "отрезка", "отрезков")
    }

    private func transport(_ symbol: String, _ help: String, active: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 14)) }
            .buttonStyle(QuietButtonStyle(active: active)).help(help).accessibilityLabel(help)
    }
}
