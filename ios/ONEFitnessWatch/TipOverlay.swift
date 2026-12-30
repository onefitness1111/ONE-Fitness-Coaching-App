import SwiftUI

struct TipOverlay: View {
    @EnvironmentObject var store: WatchSessionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tip: WatchTip

    var body: some View {
        ZStack {
            Color.black.opacity(0.82).ignoresSafeArea()
            VStack(spacing: 6) {
                if let label = store.bannerLabel { SampleBanner(label: label) }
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
                VStack(spacing: 4) {
                    Button("Got it") { store.dismissTip() }
                        .font(WatchTheme.title(12))
                        .foregroundStyle(WatchTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(WatchTheme.txt)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button("Skip All Tips") { store.skipAllTips() }
                        .font(WatchTheme.body(11))
                        .foregroundStyle(WatchTheme.mute)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(8)
            .background(WatchTheme.card)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(WatchTheme.accent, lineWidth: 1.5)
            )
            .padding(.horizontal, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(tip.title). \(tip.sentence)")
        .accessibilityAddTraits(.isModal)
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
