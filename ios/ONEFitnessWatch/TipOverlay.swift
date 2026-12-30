import SwiftUI

struct TipOverlay: View {
    @EnvironmentObject var store: WatchSessionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tip: WatchTip

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.82).ignoresSafeArea()
            VStack(spacing: 6) {
                if let label = store.bannerLabel { SampleBanner(label: label) }
                if tip.usesCrownDemo {
                    crownCopy
                } else {
                    Text(tip.title)
                        .font(WatchTheme.title(13))
                        .foregroundStyle(WatchTheme.txt)
                    gestureArt
                        .frame(height: 28)
                        .accessibilityHidden(true)
                    Text(tip.sentence)
                        .font(WatchTheme.body(11))
                        .foregroundStyle(WatchTheme.txt)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.7)
                        .fixedSize(horizontal: false, vertical: true)
                }
                tipButtons
            }
            .padding(8)
            .padding(.trailing, tip.usesCrownDemo ? 52 : 0)
            .background(WatchTheme.card)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(WatchTheme.accent, lineWidth: 1.5)
            )
            .padding(.horizontal, 4)
            if tip.usesCrownDemo {
                CrownDemoArt(reduceMotion: reduceMotion)
                    .padding(.top, 28)
                    .padding(.trailing, 14)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(tip.title). \(tip.sentence)")
        .accessibilityAddTraits(.isModal)
    }

    private var crownCopy: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tip.title)
                .font(WatchTheme.title(13))
                .foregroundStyle(WatchTheme.txt)
            Text(tip.sentence)
                .font(WatchTheme.body(11))
                .foregroundStyle(WatchTheme.txt)
                .multilineTextAlignment(.leading)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tipButtons: some View {
        VStack(spacing: 4) {
            Button {
                store.dismissTip()
            } label: {
                Text("Got it")
                    .font(WatchTheme.title(12))
                    .foregroundStyle(WatchTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(WatchTheme.txt)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            Button("Skip All Tips") { store.skipAllTips() }
                .font(WatchTheme.body(11))
                .foregroundStyle(WatchTheme.mute)
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var gestureArt: some View {
        if reduceMotion {
            Image(systemName: staticSymbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(WatchTheme.accent)
        } else {
            TimelineView(.animation(minimumInterval: 0.38, paused: false)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                Image(systemName: animatedSymbol(t))
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(WatchTheme.accent)
                    .offset(x: offsetX(t), y: offsetY(t))
                    .rotationEffect(.degrees(rotation(t)))
                    .animation(WatchTheme.luxury, value: t)
            }
        }
    }

    private var staticSymbol: String {
        switch tip.gesture {
        case .swipeHorizontal: return "arrow.left.and.right"
        case .swipeVertical: return "arrow.up.and.down"
        case .crown: return "digitalcrown.horizontal.arrow.clockwise"
        case .hold: return "hand.tap"
        case .haptic: return "waveform"
        case .offline: return "icloud.slash"
        case .check: return "checkmark"
        default: return "hand.point.up.left"
        }
    }

    private func animatedSymbol(_ t: TimeInterval) -> String { staticSymbol }

    private func offsetX(_ t: TimeInterval) -> CGFloat {
        guard tip.gesture == .swipeHorizontal else { return 0 }
        return CGFloat(sin(t * 2.2) * 10)
    }

    private func offsetY(_ t: TimeInterval) -> CGFloat {
        guard tip.gesture == .swipeVertical else { return 0 }
        return CGFloat(sin(t * 2.2) * 8)
    }

    private func rotation(_ t: TimeInterval) -> Double {
        guard tip.gesture == .crown else { return 0 }
        return sin(t * 2.0) * 18
    }
}

/// Ridged crown on the right edge, turning with a curved arrow.
/// Reduce Motion shows the same crown and arrow without rotation.
struct CrownDemoArt: View {
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let turn = reduceMotion ? 0 : easedTurn(context.date.timeIntervalSinceReferenceDate)
            let value = reduceMotion ? 8 : demoValue(context.date.timeIntervalSinceReferenceDate)
            VStack(spacing: 2) {
                ZStack {
                    RidgedCrown()
                        .fill(WatchTheme.accent)
                        .frame(width: 16, height: 22)
                        .rotationEffect(.degrees(turn))
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(WatchTheme.txt)
                        .offset(x: 10, y: -9)
                        .rotationEffect(.degrees(reduceMotion ? 0 : turn * 0.35))
                }
                .frame(width: 30, height: 34)
                Text("\(value)")
                    .font(WatchTheme.title(11))
                    .foregroundStyle(WatchTheme.txt)
                    .monospacedDigit()
            }
        }
    }

    /// One calm turn, ease-out, then the loop starts again. No bounce.
    private func easedTurn(_ t: TimeInterval) -> Double {
        let cycle = 1.6
        let p = t.truncatingRemainder(dividingBy: cycle) / cycle
        let eased = 1 - pow(1 - p, 3)
        return eased * 46
    }

    private func demoValue(_ t: TimeInterval) -> Int {
        let cycle = 1.6
        let p = t.truncatingRemainder(dividingBy: cycle) / cycle
        let eased = 1 - pow(1 - p, 3)
        let wave = p < 0.5 ? eased : (1 - eased)
        return 8 + Int((wave * 2).rounded())
    }
}

struct RidgedCrown: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let body = CGRect(
            x: rect.midX - rect.width * 0.28,
            y: rect.minY + rect.height * 0.12,
            width: rect.width * 0.56,
            height: rect.height * 0.76
        )
        path.addRoundedRect(in: body, cornerSize: CGSize(width: 3, height: 3))
        let ridgeCount = 5
        for index in 0..<ridgeCount {
            let y = body.minY + CGFloat(index) * (body.height / CGFloat(ridgeCount))
            path.addRect(CGRect(x: body.minX - 2, y: y + 1, width: body.width + 4, height: 1.2))
        }
        return path
    }
}

struct HintBanner: View {
    @EnvironmentObject var store: WatchSessionStore
    let tip: WatchTip

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(tip.sentence)
                .font(WatchTheme.body(10))
                .foregroundStyle(WatchTheme.txt)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("OK") { store.dismissHint() }
                .font(WatchTheme.body(10))
                .foregroundStyle(WatchTheme.mute)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(WatchTheme.card)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(WatchTheme.line, lineWidth: 1)
        )
        .accessibilityLabel(tip.sentence)
    }
}

struct HelpView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let label = store.bannerLabel { SampleBanner(label: label) }
                Text("Help")
                    .font(WatchTheme.title(15))
                    .foregroundStyle(WatchTheme.txt)
                Button("Reset all tips") { store.resetTips() }
                    .font(WatchTheme.body(12))
                    .foregroundStyle(WatchTheme.warning)
                ForEach(TipDirector.helpTips, id: \.self) { tip in
                    Button {
                        store.replayTip(tip)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tip.title)
                                .font(WatchTheme.title(12))
                                .foregroundStyle(WatchTheme.txt)
                            Text(tip.sentence)
                                .font(WatchTheme.body(10))
                                .foregroundStyle(WatchTheme.mute)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(WatchTheme.line, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
                Button("Back") { store.showHelp = false }
                    .font(WatchTheme.body(12))
                    .foregroundStyle(WatchTheme.mute)
            }
        }
    }
}
