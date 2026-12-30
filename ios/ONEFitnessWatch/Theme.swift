import SwiftUI

enum WatchTheme {
    static let bg = Color.black
    static let txt = Color.white
    static let mute = Color(red: 142 / 255, green: 142 / 255, blue: 147 / 255)
    static let bodyText = Color(red: 209 / 255, green: 209 / 255, blue: 214 / 255)
    static let card = Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255)
    static let track = Color(red: 44 / 255, green: 44 / 255, blue: 46 / 255)
    static let chip = Color.white.opacity(0.16)
    static let placeholder = mute
    static let accent = Color.white
    static let warning = Color.white
    static let onAccent = Color.black

    static let luxury = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.38)

    static func title(_ size: CGFloat = 15) -> Font {
        .system(size: size, weight: .bold)
    }

    static func body(_ size: CGFloat = 13) -> Font {
        .system(size: size, weight: .regular)
    }

    static func display(_ size: CGFloat = 22) -> Font {
        .system(size: size, weight: .bold).monospacedDigit()
    }
}

struct WatchPrimaryButton: View {
    let title: String
    var height: CGFloat = 42
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(WatchTheme.onAccent)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(WatchTheme.txt)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

struct WatchGhostButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(WatchTheme.txt)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(WatchTheme.card)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
