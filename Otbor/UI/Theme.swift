import SwiftUI

enum Theme {
    static let window = Color(red: 0x17 / 255, green: 0x19 / 255, blue: 0x1C / 255)
    static let stage = Color(red: 0x0E / 255, green: 0x0F / 255, blue: 0x11 / 255)
    static let panel = Color(red: 0x1D / 255, green: 0x20 / 255, blue: 0x24 / 255)
    static let raised = Color(red: 0x2A / 255, green: 0x2E / 255, blue: 0x33 / 255)
    static let line = Color.white.opacity(0.07)
    static let text = Color(red: 0xE9 / 255, green: 0xEB / 255, blue: 0xED / 255)
    static let secondary = Color(red: 0xA0 / 255, green: 0xA6 / 255, blue: 0xAE / 255)
    static let approve = Color(red: 0x6C / 255, green: 0xC4 / 255, blue: 0x95 / 255)
    static let reject = Color(red: 0xEC / 255, green: 0x7B / 255, blue: 0x6B / 255)
    static let mark = Color(red: 0xF0 / 255, green: 0xBD / 255, blue: 0x5B / 255)

    static func color(_ status: Status) -> Color {
        switch status {
        case .new: secondary
        case .approved: approve
        case .rejected: reject
        }
    }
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

/// «1 отрезок», «3 отрезка», «5 отрезков».
func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
    let tens = n % 100, ones = n % 10
    let word = (11...14).contains(tens) ? many : ones == 1 ? one : (2...4).contains(ones) ? few : many
    return "\(n) \(word)"
}

struct KeyCap: View {
    var key: String
    var color: Color = Theme.secondary
    var body: some View {
        Text(key)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 17)
            .background(color.opacity(0.14), in: .rect(cornerRadius: 4))
    }
}

/// Кнопка решения: крупная, с подписью клавиши.
struct DecisionButtonStyle: ButtonStyle {
    var color: Color
    var filled = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(filled ? Color.black.opacity(0.85) : color)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(filled ? color : color.opacity(hovering ? 0.22 : 0.13), in: .rect(cornerRadius: 9))
            .brightness(filled && hovering ? 0.06 : 0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onHover { hovering = $0 }
            .contentShape(.rect)
    }
}

struct QuietButtonStyle: ButtonStyle {
    var active = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(active ? Theme.mark : Theme.text)
            .padding(.horizontal, 9)
            .frame(minWidth: 32, minHeight: 32)
            .background(Color.white.opacity(configuration.isPressed ? 0.14 : hovering ? 0.08 : 0), in: .rect(cornerRadius: 8))
            .onHover { hovering = $0 }
            .contentShape(.rect)
    }
}
