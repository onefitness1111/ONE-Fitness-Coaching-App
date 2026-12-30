import SwiftUI

enum WatchTheme {
    static let bg = Color.black
    static let card = Color(red: 0.086, green: 0.086, blue: 0.090)
    static let line = Color(red: 0.165, green: 0.165, blue: 0.173)
    static let txt = Color.white
    static let mute = Color(red: 0.545, green: 0.541, blue: 0.522)
    static let placeholder = Color(red: 0.62, green: 0.62, blue: 0.64)
    static let accent = Color(red: 0.851, green: 0.851, blue: 0.851)
    static let warning = Color(red: 0.851, green: 0.647, blue: 0.192)
    static let onAccent = Color.black

    static let luxury = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.38)

    static func title(_ size: CGFloat = 15) -> Font {
        .custom("Montserrat-SemiBold", size: size)
    }

    static func body(_ size: CGFloat = 13) -> Font {
        .custom("Montserrat-Medium", size: size)
    }

    static func display(_ size: CGFloat = 22) -> Font {
        .custom("BebasNeue-Regular", size: size)
    }
}

struct SampleBanner: View {
    var label: String = "SAMPLE DATA"

    var body: some View {
        Text(label)
            .font(WatchTheme.body(9))
            .tracking(0.8)
            .foregroundStyle(WatchTheme.warning)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 1)
    }
}

struct WatchPrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(WatchTheme.title(13))
                .foregroundStyle(WatchTheme.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(WatchTheme.txt)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
