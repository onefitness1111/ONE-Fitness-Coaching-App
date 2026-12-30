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
            .padding(.trailing, tip.usesCrownDemo ? 78 : 0)
            .background(WatchTheme.card)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(WatchTheme.accent, lineWidth: 1.5)
            )
            .padding(.horizontal, 4)
            if tip.usesCrownDemo {
                CrownDemoArt(reduceMotion: reduceMotion)
                    .padding(.top, 16)
                    .padding(.trailing, 1)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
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

/// Flat line-art Digital Crown on the right edge, beside the physical crown.
/// Ridges roll upward in a seamless loop. Reduce Motion shows the same drawing still.
struct CrownDemoArt: View {
    let reduceMotion: Bool
    var compact: Bool = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let ridgePhase = reduceMotion ? 0.0 : ridgeLoop(t)
            let pulse = reduceMotion ? 1.0 : arrowPulse(t)
            VStack(spacing: compact ? 1 : 2) {
                CrownLineArt(ridgePhase: ridgePhase, pulse: pulse)
                    .frame(width: compact ? 28 : 42, height: compact ? 32 : 48)
                Text("TURN THE CROWN")
                    .font(WatchTheme.body(compact ? 5 : 6))
                    .tracking(0.2)
                    .foregroundStyle(WatchTheme.txt)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: compact ? 36 : 52)
                    .minimumScaleFactor(0.7)
            }
        }
    }

    /// Steady upward roll. One ridge spacing per cycle, then the loop repeats.
    private func ridgeLoop(_ t: TimeInterval) -> Double {
        let cycle = 1.35
        return t.truncatingRemainder(dividingBy: cycle) / cycle
    }

    /// Gentle gold pulse, ease-out, no bounce.
    private func arrowPulse(_ t: TimeInterval) -> Double {
        let cycle = 1.7
        let p = t.truncatingRemainder(dividingBy: cycle) / cycle
        let rise = p < 0.5 ? p * 2 : (1 - p) * 2
        let eased = 1 - pow(1 - rise, 2)
        return 0.62 + 0.38 * eased
    }
}

struct CrownLineArt: View {
    let ridgePhase: Double
    let pulse: Double

    var body: some View {
        Canvas { context, size in
            let gold = WatchTheme.warning.opacity(pulse)
            let stroke = Color.white.opacity(0.92)
            let barrelW = size.width * 0.42
            let barrelH = size.height * 0.62
            let barrel = CGRect(
                x: size.width * 0.50 - barrelW / 2,
                y: size.height * 0.16,
                width: barrelW,
                height: barrelH
            )
            let pill = Path(roundedRect: barrel, cornerSize: CGSize(width: barrelW / 2, height: barrelW / 2))

            context.drawLayer { layer in
                layer.clip(to: pill)
                let ridgeCount = 7
                let spacing = barrel.height / CGFloat(ridgeCount)
                let shift = CGFloat(ridgePhase) * spacing
                for index in -1...(ridgeCount + 1) {
                    let y = barrel.minY + CGFloat(index) * spacing - shift
                    var ridge = Path()
                    ridge.move(to: CGPoint(x: barrel.minX + 2.2, y: y))
                    ridge.addLine(to: CGPoint(x: barrel.maxX - 2.2, y: y))
                    layer.stroke(ridge, with: .color(stroke), style: StrokeStyle(lineWidth: 1.05, lineCap: .round))
                }
            }
            context.stroke(pill, with: .color(stroke), style: StrokeStyle(lineWidth: 1.35, lineCap: .round))

            let orbit = barrel.insetBy(dx: -7.2, dy: -5.4)
            let ellipse = Path(ellipseIn: orbit)
            context.stroke(ellipse, with: .color(stroke), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            context.stroke(
                ellipse.trimmedPath(from: 0.52, to: 0.78),
                with: .color(gold),
                style: StrokeStyle(lineWidth: 1.45, lineCap: .round)
            )

            let tip = CGPoint(x: orbit.minX + 0.4, y: orbit.midY - 1.5)
            var arrow = Path()
            arrow.move(to: CGPoint(x: tip.x - 3.1, y: tip.y + 4.4))
            arrow.addLine(to: tip)
            arrow.addLine(to: CGPoint(x: tip.x + 3.1, y: tip.y + 4.4))
            context.stroke(arrow, with: .color(gold), style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
        }
    }
}

struct HintBanner: View {
    @EnvironmentObject var store: WatchSessionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tip: WatchTip

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(tip.sentence)
                .font(WatchTheme.body(10))
                .foregroundStyle(WatchTheme.txt)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if tip.gesture == .crown {
                CrownDemoArt(reduceMotion: reduceMotion, compact: true)
                    .accessibilityHidden(true)
            }
            Button {
                store.dismissHint()
            } label: {
                Text("OK")
                    .font(WatchTheme.body(10))
                    .foregroundStyle(WatchTheme.txt)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(WatchTheme.line, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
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
