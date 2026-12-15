import SwiftUI

/// The panel's own button: a quiet plate, or the brand colour when
/// `prominent`, that lights up under the pointer.
struct PanelButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, prominent: prominent)
    }

    private struct Face: View {
        let configuration: Configuration
        let prominent: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var size

        private var metrics: (font: CGFloat, horizontal: CGFloat, vertical: CGFloat, radius: CGFloat) {
            switch size {
            case .mini, .small: (11, 8, 3, 6)
            case .large, .extraLarge: (13, 16, 7, 14)
            default: (13, 10, 4, 7)
            }
        }

        private var text: Color {
            if prominent { return .white }
            return configuration.role == .destructive ? .red : .primary
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: metrics.radius, style: .continuous)
            configuration.label
                .font(.system(size: metrics.font, weight: prominent ? .medium : .regular))
                .foregroundStyle(text)
                .padding(.horizontal, metrics.horizontal)
                .padding(.vertical, metrics.vertical)
                .background(prominent ? AnyShapeStyle(BrandColor.color) : AnyShapeStyle(Color.primary.opacity(0.1)), in: shape)
                .overlay(Color.primary.opacity(configuration.isPressed ? 0.14 : hovered ? 0.07 : 0), in: shape)
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.45)
                .onHover { hovered = $0 && enabled }
                .animation(.easeOut(duration: 0.12), value: hovered)
        }
    }
}

/// The panel's checkbox, in the brand colour, with an outline that shows
/// under the pointer.
struct PanelCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        let configuration: Configuration
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let box = RoundedRectangle(cornerRadius: 4, style: .continuous)
            HStack(spacing: 7) {
                ZStack {
                    box.fill(configuration.isOn ? AnyShapeStyle(BrandColor.color) : AnyShapeStyle(Color.primary.opacity(hovered ? 0.2 : 0.12)))
                    box.strokeBorder(configuration.isOn ? Color.white.opacity(hovered ? 0.5 : 0) : Color.primary.opacity(hovered ? 0.5 : 0.2), lineWidth: 1)
                    if configuration.isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 15, height: 15)
                configuration.label
            }
            .contentShape(Rectangle())
            .onTapGesture { configuration.isOn.toggle() }
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 && enabled }
            .animation(.easeOut(duration: 0.12), value: hovered)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            }
        }
    }
}
