import SwiftUI
import WatchKit

/// Sizes follow the watch's real screen. 45mm is 198×242 points; every other
/// watchOS 10 size, 40mm through 49mm, scales from those bounds.
enum WatchScale {
    static var bounds: CGSize { WKInterfaceDevice.current().screenBounds.size }
    static var width: CGFloat { bounds.width }
    static var height: CGFloat { bounds.height }
    static var x: CGFloat { width / 198 }
    static var y: CGFloat { height / 242 }
    static var fit: CGFloat { min(x, y) }

    static func px(_ value: CGFloat) -> CGFloat { (value * x).rounded() }
    static func py(_ value: CGFloat) -> CGFloat { (value * y).rounded() }
    static func pf(_ value: CGFloat) -> CGFloat { max(1, (value * fit).rounded()) }

    static var numeral: CGFloat { px(40) }
    static var chip: CGFloat { max(9, pf(10)) }
    static var title: CGFloat { pf(16) }
    static var meta: CGFloat { max(10, pf(11)) }
    static var primaryHeight: CGFloat { max(36, py(42)) }
    static var ghostHeight: CGFloat { max(30, py(36)) }
    static var sidePad: CGFloat { max(8, px(10)) }
    static var bottomPad: CGFloat { max(6, py(8)) }
    static var gap: CGFloat { max(5, py(6)) }
    static var metricNumeral: CGFloat { pf(26) }

    /// Gap and padding follow the laid-out view, so 40mm through 49mm stay proportional.
    static func gap(in size: CGSize) -> CGFloat {
        max(4, (6 * size.height / 242).rounded())
    }

    static func bottomPad(in size: CGSize) -> CGFloat {
        max(6, (8 * size.height / 242).rounded())
    }

    static func sidePad(in size: CGSize) -> CGFloat {
        max(8, (10 * size.width / 198).rounded())
    }

    /// 72pt at 41mm (215pt tall) and 84pt at 45mm (242pt tall), scaled by screen height.
    static var ringDiameter: CGFloat {
        if height <= 215 {
            return max(56, (72 * height / 215).rounded())
        }
        return (72 + (height - 215) * (12 / 27)).rounded()
    }
}

/// Fixed countdown ring. Diameter comes from screen height so it cannot collapse.
struct WatchCountdownRing: View {
    let diameter: CGFloat
    let progress: CGFloat
    let clock: String
    let label: String

    var body: some View {
        let stroke = max(5, (diameter * 0.075).rounded())
        ZStack {
            Circle()
                .stroke(WatchTheme.track, lineWidth: stroke)
                .padding(stroke / 2)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.white, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(stroke / 2)
            VStack(spacing: max(1, diameter * 0.02)) {
                Text(clock)
                    .font(.system(size: diameter * 0.28, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(WatchTheme.txt)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(label)
                    .font(.system(size: diameter * 0.11, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(WatchTheme.txt)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(width: diameter * 0.70, height: diameter * 0.70)
        }
        .frame(width: diameter, height: diameter)
        .fixedSize()
        .layoutPriority(1)
    }
}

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
    var height: CGFloat = WatchScale.primaryHeight
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: height < 28 ? 13 : 15, weight: .bold))
                .foregroundStyle(WatchTheme.onAccent)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(WatchTheme.txt)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle().inset(by: -max(0, (36 - height) / 2)))
        .accessibilityLabel(title)
    }
}

struct WatchGhostButton: View {
    let title: String
    var height: CGFloat = WatchScale.ghostHeight
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: height < 24 ? 12 : 14, weight: .semibold))
                .foregroundStyle(WatchTheme.txt)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(WatchTheme.card)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle().inset(by: -max(0, (36 - height) / 2)))
    }
}
