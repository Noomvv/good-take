import SwiftUI

/// Нижняя панель: лента кадров, время и решения.
struct Controls: View {
    var library: Library
    var player: PlayerModel
    var clip: Clip
    var url: URL

    private var hasTime: Bool { clip.kind != .photo && clip.playable != false }

    var body: some View {
        VStack(spacing: 18) {
            if hasTime {
                Timeline(library: library, player: player, clip: clip, url: url).id(clip.id).padding(.top, 4)
            }
            // В узком окне остаются клавиши без подписей, но все кнопки на месте.
            ViewThatFits(in: .horizontal) {
                row(compact: false)
                row(compact: true)
            }
            .frame(height: 42)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 18)
        .glass()
    }

    private func row(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 8) {
            if hasTime {
                VStack(alignment: .leading, spacing: 0) {
                    Text(brief(player.time)).font(.system(size: 21, weight: .semibold)).monospacedDigit()
                    Text("из \(brief(clip.duration ?? 0))").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Theme.secondary)
                }
                .fixedSize()
                .padding(.trailing, compact ? 0 : 6)

                HStack(spacing: 0) {
                    transport("backward.fill", "Назад (J), ещё раз быстрее", active: player.rate < 0) { player.shuttle(-1, duration: clip.duration ?? 0) }
                    transport(player.isPlaying ? "pause.fill" : "play.fill", "Пуск и пауза (пробел, K)") { player.toggle(duration: clip.duration ?? 0) }
                    transport("forward.fill", "Вперёд (L), ещё раз быстрее", active: player.rate > 1) { player.shuttle(1, duration: clip.duration ?? 0) }
                }
                .overlay(alignment: .top) {
                    if abs(player.rate) > 1 {
                        Text("×\(Int(abs(player.rate)))").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.mark).offset(y: -9)
                    }
                }

                Spacer(minLength: 4)

                Button { library.setIn(player.time) } label: { PillLabel(title: compact ? "" : "Начало", key: "I") }
                    .buttonStyle(PillStyle(active: library.markIn != nil, inset: 14)).fixedSize().help("Начало отрезка (I)").accessibilityLabel("Начало отрезка")
                    .disabled(!library.canMark)
                Button { library.setOut(player.time) } label: { PillLabel(title: compact ? "" : "Конец", key: "O") }
                    .buttonStyle(PillStyle(active: library.markOut != nil, inset: 14)).fixedSize().help("Конец отрезка (O)").accessibilityLabel("Конец отрезка")
                    .disabled(!library.canMark)
            } else {
                Spacer(minLength: 4)
            }

            if clip.status != .rejected {
                Button { library.reject() } label: { PillLabel(title: "Брак", key: "X") }
                    .buttonStyle(PillStyle(tone: .reject, inset: 14)).fixedSize().padding(.leading, compact ? 0 : 4)
            }
            if library.hasMarks {
                Button { library.saveSegment(at: player.time) } label: { PillLabel(title: compact ? "Отрезок" : "Сохранить отрезок", key: "⏎") }
                    .buttonStyle(PillStyle(tone: .mark)).fixedSize()
            } else {
                Button { library.approve() } label: { PillLabel(title: compact ? "Годится" : approveTitle, key: "⏎") }
                    .buttonStyle(PillStyle(tone: .approve)).fixedSize()
            }
        }
    }

    /// Часы показываем, только если клип длиннее часа.
    private func brief(_ seconds: Double) -> String {
        let text = Timecode.string(seconds, frameSeconds: clip.frameSeconds)
        return (clip.duration ?? 0) < 3600 ? String(text.dropFirst(3)) : text
    }

    private var approveTitle: String {
        if clip.status == .approved { return "Дальше" }
        if clip.segments.isEmpty { return clip.kind == .photo ? "Годится" : "Годен целиком" }
        return "Одобрить " + plural(clip.segments.count, "отрезок", "отрезка", "отрезков")
    }

    private func transport(_ symbol: String, _ help: String, active: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 18)) }
            .buttonStyle(IconStyle(active: active)).help(help).accessibilityLabel(help)
    }
}
