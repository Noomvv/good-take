import SwiftUI

/// Перед сохранением таймлайна: что в него войдёт и с какой частотой кадров.
struct TimelinePanel: View {
    var library: Library
    var draft: Library.TimelineDraft

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).contentShape(.rect).onTapGesture { library.timelineDraft = nil }
            VStack(alignment: .leading, spacing: 0) {
                Text("Таймлайн для Resolve").font(.system(size: 22, weight: .bold))
                Text("\(title), \(plural(rates.pieces, "отрезок", "отрезка", "отрезков"))")
                    .font(.system(size: 14)).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle).padding(.top, 4)

                Text("Кадров в секунду").font(.system(size: 15, weight: .semibold)).padding(.top, 22)
                HStack(spacing: 4) {
                    ForEach(draft.options, id: \.self) { frame in
                        let active = frame == draft.frame
                        Button { library.timelineDraft?.pick(frame) } label: {
                            Text(FrameRates.title(frame)).font(.system(size: 14, weight: .semibold)).monospacedDigit().lineLimit(1).fixedSize()
                                .foregroundStyle(active ? Theme.onApprove : .white)
                                .padding(.horizontal, 10)
                                .frame(minWidth: 44, maxWidth: .infinity).frame(height: 34)
                                .background(active ? Theme.approve : .clear, in: .capsule)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(FrameRates.title(frame)) кадров в секунду")
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(.black.opacity(0.28), in: .capsule)
                .padding(.top, 10)
                Text(hint).font(.system(size: 13)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 10)

                HStack(spacing: 8) {
                    Spacer()
                    Button { library.timelineDraft = nil } label: { PillLabel(title: "Отмена", key: "Esc") }.buttonStyle(PillStyle())
                    Button { library.saveTimeline() } label: { PillLabel(title: "Сохранить", key: "⏎") }.buttonStyle(PillStyle(tone: .approve))
                }
                .padding(.top, 24)
            }
            .padding(24)
            .frame(width: 560)
            .glass(opacity: 0.92)
            .accessibilityAddTraits(.isModal)
        }
    }

    /// Папку могли поменять в Finder, пока панель открыта.
    private var rates: FCPXML.Rates { FCPXML.rates(library.timelineClips(draft.scope)) ?? draft.rates }

    private var title: String {
        switch draft.scope {
        case .all: "Всё годное"
        case .loose: "Годное без папки"
        case .folder(let name): "Папка «\(name)»"
        }
    }

    private var hint: String {
        let rates = rates
        let source = FrameRates.title(rates.source)
        let text = rates.isMixed ? "В клипах частота разная, чаще всего \(source)." : "У клипов частота \(source)."
        return rates.usual == rates.source ? text : text + " Для таймлайна подойдёт \(FrameRates.title(rates.usual))."
    }
}
