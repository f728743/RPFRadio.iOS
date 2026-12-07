import SwiftUI

struct PlaybackControlStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(prominent && isEnabled ? Color.accentColor : Color.primary)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
            .opacity(configuration.isPressed || !isEnabled ? 0.4 : 1)
    }
}
