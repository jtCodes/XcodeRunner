import SwiftUI

/// A single surface for each floating group of controls.
struct RunnerGlass: ViewModifier {
    let cornerRadius: CGFloat
    var interactive = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency || contrast == .increased {
            content.background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(.secondary.opacity(contrast == .increased ? 0.7 : 0.25)))
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(interactive && isEnabled), in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(.quaternary))
        }
    }
}
