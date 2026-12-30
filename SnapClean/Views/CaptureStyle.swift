import SwiftUI

extension Color {
    static let snapGradient = LinearGradient(
        colors: [Color(red: 0.29, green: 0.34, blue: 0.88), Color(red: 0.51, green: 0.24, blue: 0.84)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
}

struct CaptureActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: prominent ? .semibold : .medium))
            .foregroundStyle(prominent && enabled ? Color.white : .primary)
            .padding(.horizontal, prominent ? 15 : 10)
            .frame(minHeight: prominent ? 34 : 30)
            .background {
                if prominent && enabled { Color.snapGradient }
                else { Color.primary.opacity(0.065) }
            }
            .overlay(Color.primary.opacity(hovered && enabled ? 0.06 : 0))
            .clipShape(.rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.09)) }
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.48)
            .onHover { hovered = $0 }
    }
}

struct CaptureChoiceStyle: ButtonStyle {
    let selected: Bool
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(selected ? Color.indigo.opacity(0.16) : .primary.opacity(hovered ? 0.09 : 0.04),
                        in: .rect(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(selected ? Color.indigo : .primary.opacity(0.1), lineWidth: selected ? 2 : 1)
            }
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
