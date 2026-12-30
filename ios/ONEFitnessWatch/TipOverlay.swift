import SwiftUI

struct TipOverlay: View {
    @EnvironmentObject var store: WatchSessionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tip: WatchTip

    var body: some View {
        GeometryReader { geo in
            let top = max(18, geo.size.height * 0.10)
            let bottom = max(16, geo.size.height * 0.08)
            ZStack(alignment: .bottom) {
                Color.black.ignoresSafeArea()
                tipCard(compact: geo.size.height < 220)
                    .frame(maxHeight: geo.size.height - top - bottom, alignment: .top)
                    .padding(.bottom, bottom)
                    .offset(y: -6)
            }
        }
    }

    private func tipCard(compact: Bool) -> some View {
        VStack(spacing: compact ? 4 : 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: compact ? 3 : 4) {
                    Text(tip.title)
                        .font(.system(size: compact ? 16 : WatchScale.pf(18), weight: .bold))
                        .foregroundStyle(WatchTheme.txt)
                    if !tip.usesCrownDemo {
                        gestureArt
                            .frame(height: 20)
                            .accessibilityHidden(true)
                    }
                    Text(tip.sentence)
                        .font(.system(size: compact ? 12 : 13))
                        .foregroundStyle(WatchTheme.bodyText)
                        .lineSpacing(compact ? 0 : 2)
                        .lineLimit(compact ? 3 : 4)
                        .minimumScaleFactor(0.85)
                }
                if tip.usesCrownDemo {
                    CrownDemoArt(reduceMotion: reduceMotion, compact: compact)
                        .accessibilityHidden(true)
                }
            }
            WatchPrimaryButton(title: "Got it", height: compact ? 32 : 38) { store.dismissTip() }
            Button("Skip all tips") { store.skipAllTips() }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WatchTheme.mute)
                .buttonStyle(.plain)
                .frame(minHeight: compact ? 20 : 28)
        }
        .padding(.horizontal, 12)
        .padding(.top, compact ? 8 : 10)
        .padding(.bottom, compact ? 8 : 8)
        .background(WatchTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(tip.title). \(tip.sentence)")
        .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder
    private var gestureArt: some View {
        Image(systemName: staticSymbol)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(WatchTheme.txt)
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
}

/// Digital Crown on the right of the tip card. Ridges roll upward.
/// Reduce Motion shows the same drawing still. No gold.
struct CrownDemoArt: View {
    let reduceMotion: Bool
    var compact: Bool = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let ridgePhase = reduceMotion ? 0.0 : t.truncatingRemainder(dividingBy: 1.35) / 1.35
            CrownLineArt(ridgePhase: ridgePhase)
                .frame(width: compact ? 28 : 36, height: compact ? 32 : 42)
        }
    }
}

struct CrownLineArt: View {
    let ridgePhase: Double

    var body: some View {
        Canvas { context, size in
            let stroke = Color.white
            let ridge = WatchTheme.mute
            let barrelW = size.width * 0.46
            let barrelH = size.height * 0.78
            let barrel = CGRect(
                x: size.width * 0.58 - barrelW / 2,
                y: size.height * 0.11,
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
                    var line = Path()
                    line.move(to: CGPoint(x: barrel.minX + 2, y: y))
                    line.addLine(to: CGPoint(x: barrel.maxX - 2, y: y))
                    layer.stroke(line, with: .color(ridge), style: StrokeStyle(lineWidth: 1.05, lineCap: .round))
                }
            }
            context.stroke(pill, with: .color(stroke), style: StrokeStyle(lineWidth: 1.35, lineCap: .round))

            var arrow = Path()
            arrow.addArc(
                center: CGPoint(x: barrel.minX - 1, y: barrel.midY),
                radius: 7,
                startAngle: .degrees(140),
                endAngle: .degrees(250),
                clockwise: false
            )
            context.stroke(arrow, with: .color(stroke), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            let tip = CGPoint(x: barrel.minX - 6.5, y: barrel.midY - 5.2)
            var head = Path()
            head.move(to: CGPoint(x: tip.x - 2.4, y: tip.y + 2.2))
            head.addLine(to: tip)
            head.addLine(to: CGPoint(x: tip.x + 2.6, y: tip.y + 1.4))
            context.stroke(head, with: .color(stroke), style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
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
                .font(.system(size: 11))
                .foregroundStyle(WatchTheme.bodyText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if tip.gesture == .crown {
                CrownDemoArt(reduceMotion: reduceMotion, compact: true)
                    .accessibilityHidden(true)
            }
            Button("OK") { store.dismissHint() }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(WatchTheme.txt)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(WatchTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 6)
        .accessibilityLabel(tip.sentence)
    }
}

struct HelpView: View {
    @EnvironmentObject var store: WatchSessionStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Help")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(WatchTheme.txt)
                Button("Reset all tips") { store.resetTips() }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WatchTheme.mute)
                ForEach(TipDirector.helpTips, id: \.self) { tip in
                    Button {
                        store.replayTip(tip)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tip.title)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(WatchTheme.txt)
                            Text(tip.sentence)
                                .font(.system(size: 11))
                                .foregroundStyle(WatchTheme.mute)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(WatchTheme.card)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                Button("Back") { store.showHelp = false }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WatchTheme.mute)
            }
            .padding(.horizontal, 10)
        }
        .scrollIndicators(.hidden)
    }
}
