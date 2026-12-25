import SwiftUI

enum Theme {
    static let text = Color.white
    static let secondary = Color.white.opacity(0.72)
    static let approve = Color(red: 95 / 255, green: 211 / 255, blue: 154 / 255)
    static let onApprove = Color(red: 6 / 255, green: 36 / 255, blue: 23 / 255)
    static let reject = Color(red: 1, green: 107 / 255, blue: 87 / 255)
    static let rejectText = Color(red: 1, green: 180 / 255, blue: 168 / 255)
    static let mark = Color(red: 1, green: 197 / 255, blue: 61 / 255)
    static let glass = Color(red: 22 / 255, green: 21 / 255, blue: 20 / 255)
    static let solid = Color(red: 25 / 255, green: 25 / 255, blue: 25 / 255)
    static let field = Color.white.opacity(0.09)
    static let pill = Color.white.opacity(0.13)
}

extension Status {
    var title: String {
        switch self {
        case .new: "Новые"
        case .approved: "Годные"
        case .rejected: "Брак"
        }
    }
}

extension EnvironmentValues {
    /// Чёрный фон: панели сплошные, без стекла.
    @Entry var blackBackground = false
}

/// Стеклянная панель. Фон окна уже размыт, поэтому стеклу достаточно тонировки и блика.
private struct Glass: ViewModifier {
    @Environment(\.blackBackground) private var black
    var radius: CGFloat
    var tint: Color
    var opacity: Double

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(black ? AnyShapeStyle(Theme.solid) : AnyShapeStyle(tint.opacity(opacity)), in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(black ? 0.09 : 0.24), .white.opacity(black ? 0.09 : 0.11)], startPoint: .top, endPoint: .init(x: 0.5, y: 0.25)),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
            .background { if !black { shape.fill(.black.opacity(0.3)).blur(radius: 16).offset(y: 6).padding(4) } }
    }
}

extension View {
    func glass(_ radius: CGFloat = 22, tint: Color = Theme.glass, opacity: Double = 0.66) -> some View {
        modifier(Glass(radius: radius, tint: tint, opacity: opacity))
    }
}

/// Квадратик с клавишей.
struct KeyCap: View {
    enum Tone { case plain, approve, reject, onImage }
    var key: String
    var tone = Tone.plain

    var body: some View {
        Group {
            if key == "⏎" { Image(systemName: "return").font(.system(size: 12, weight: .bold)) } else { Text(key).font(.system(size: 14, weight: .semibold)) }
        }
        .foregroundStyle(tone == .approve ? Theme.onApprove : tone == .reject ? Theme.rejectText : .white)
        .frame(width: 26, height: 26)
        .background(tone == .approve ? Theme.approve : tone == .onImage ? .black.opacity(0.55) : .white.opacity(0.2), in: .rect(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}

/// Кнопка-пилюля. Рядом с подписью приглушённая клавиша.
struct PillLabel: View {
    var title: String
    var key = ""
    var symbol: String?

    var body: some View {
        HStack(spacing: 8) {
            if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .semibold)) }
            if !title.isEmpty { Text(title) }
            if key == "⏎" {
                Image(systemName: "return").font(.system(size: 11, weight: .bold)).opacity(0.7)
            } else if !key.isEmpty {
                Text(key).font(.system(size: 12, weight: .semibold)).opacity(0.72)
            }
        }
        .lineLimit(1)
    }
}

struct PillStyle: ButtonStyle {
    enum Tone { case plain, approve, reject, mark, outline }
    var tone = Tone.plain
    var active = false
    var height: CGFloat = 40
    var wide = false
    var inset: CGFloat = 16
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, inset)
            .frame(maxWidth: wide ? .infinity : nil)
            .frame(height: height)
            .background(background, in: .capsule)
            .overlay { if tone == .outline { Capsule().strokeBorder(.white.opacity(0.45), lineWidth: 1.5) } }
            .brightness(hovering ? 0.06 : 0)
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(.capsule)
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        switch tone {
        case .plain, .outline: active ? Theme.mark : .white
        case .approve: Theme.onApprove
        case .mark: Color(red: 0.2, green: 0.13, blue: 0)
        case .reject: Theme.rejectText
        }
    }

    private var background: Color {
        switch tone {
        case .approve: Theme.approve
        case .mark: Theme.mark
        case .outline: .clear
        case .plain, .reject: hovering ? .white.opacity(0.19) : Theme.pill
        }
    }
}

/// Значок без подложки.
struct IconStyle: ButtonStyle {
    var active = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(active ? Theme.mark : .white)
            .frame(minWidth: 34, minHeight: 34)
            .background(.white.opacity(configuration.isPressed ? 0.2 : hovering ? 0.12 : 0), in: .rect(cornerRadius: 10))
            .contentShape(.rect)
            .onHover { hovering = $0 }
    }
}

/// Сколько в папке годного и брака.
struct ProgressRing: View {
    var approved: Int
    var rejected: Int
    var total: Int
    var size: CGFloat = 20

    var body: some View {
        let whole = Double(max(1, total)), a = Double(approved) / whole, r = Double(rejected) / whole
        let line = size * 0.19
        ZStack {
            Circle().inset(by: line / 2).stroke(.white.opacity(0.25), lineWidth: line)
            Circle().inset(by: line / 2).trim(from: 0, to: a).stroke(Theme.approve, lineWidth: line).rotationEffect(.degrees(-90))
            Circle().inset(by: line / 2).trim(from: a, to: a + r).stroke(Theme.reject, lineWidth: line).rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("годных \(approved), брака \(rejected) из \(total)")
    }
}

/// Поле ввода или заметки.
struct FieldBackground: ViewModifier {
    var focused = false
    func body(content: Content) -> some View {
        content
            .background(Theme.field, in: .rect(cornerRadius: 14, style: .continuous))
            .overlay { if focused { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.75), lineWidth: 1.5) } }
    }
}

@MainActor func releaseFocus() {
    NSApp.keyWindow?.makeFirstResponder(nil)
}
