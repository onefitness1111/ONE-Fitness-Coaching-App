import SwiftUI

struct TipOverlay: View {
    @EnvironmentObject var store: WatchSessionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tip: WatchTip

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 220
            ZStack {
                // Swallow taps so Log Set and Skip Rest stay visible but inactive,
                // matching the previous modal tip. The fill itself stays clear.
                Color.black.opacity(0.01)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                WorkoutTipPlacement {
                    tipCard(compact: compact)
                }
            }
        }
        .ignoresSafeArea()
        .modifier(WorkoutOverlaySwipe())
    }

    private func tipCard(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(tip.sentence)
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
                    .foregroundStyle(WatchTheme.txt)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if tip.usesCrownDemo {
                    CrownDemoArt(reduceMotion: reduceMotion, compact: true)
                        .accessibilityHidden(true)
                } else {
                    gestureArt
                        .accessibilityHidden(true)
                }
                TipOKButton { store.dismissTip() }
            }
            Button("Skip all tips") { store.skipAllTips() }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(WatchTheme.mute)
                .buttonStyle(.plain)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(WatchTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 8)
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

/// Places a tip card in the vertical middle, clear of the status row and the
/// bottom action (Log Set, Skip Rest, Start timer).
struct WorkoutTipPlacement<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { geo in
            let topReserve = max(42, geo.size.height * 0.20)
            let bottomReserve = max(54, geo.size.height * 0.24)
            VStack(spacing: 0) {
                Color.clear.frame(height: topReserve)
                    .allowsHitTesting(false)
                Spacer(minLength: 2)
                    .allowsHitTesting(false)
                content()
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 2)
                    .allowsHitTesting(false)
                Color.clear.frame(height: bottomReserve)
                    .allowsHitTesting(false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }
}

struct CenteredHintOverlay: View {
    let tip: WatchTip

    var body: some View {
        WorkoutTipPlacement {
            HintBanner(tip: tip)
        }
        // Clear bands pass the swipe through to rest or the live set.
        // A swipe that starts on the banner is forwarded by the modifier.
        .modifier(WorkoutOverlaySwipe())
    }
}

/// Hint and tip cards sit above the workout, so the overlay has to forward
/// the horizontal swipe. Vertical movement stays with metrics.
private struct WorkoutOverlaySwipe: ViewModifier {
    @EnvironmentObject var store: WatchSessionStore

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    if value.translation.width < -30 { store.swipe(1) }
                    if value.translation.width > 30 { store.swipe(-1) }
                }
        )
    }
}

/// Neutral dismiss control. Plain style keeps watchOS from tinting the pill.
struct TipOKButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("OK")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 10)
                .frame(minWidth: 36, minHeight: 26)
                .background(Color.white)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("OK")
    }
}

struct HintBanner: View {
    @EnvironmentObject var store: WatchSessionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tip: WatchTip

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(tip.sentence)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WatchTheme.txt)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if tip.gesture == .crown {
                CrownDemoArt(reduceMotion: reduceMotion, compact: true)
                    .accessibilityHidden(true)
            }
            TipOKButton { store.dismissHint() }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(WatchTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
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
