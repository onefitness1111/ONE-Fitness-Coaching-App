import SwiftUI

struct EquipmentIconView: View {
    let icon: EquipmentIcon
    var size: CGFloat = 14
    var showsTile: Bool = false

    var body: some View {
        let tiled = showsTile || size >= 56
        let glyph = Image(assetName)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .foregroundStyle(Color.white)
            .frame(width: size, height: size)
            .accessibilityHidden(true)

        if tiled {
            glyph
                .shadow(color: Color.white.opacity(0.35), radius: 5)
                .frame(width: 88, height: 88)
                .background(tile)
        } else {
            glyph
        }
    }

    private var assetName: String {
        if size <= 18 { return "\(icon.rawValue)-s" }
        if size <= 44 { return "\(icon.rawValue)-m" }
        return icon.rawValue
    }

    private var tile: some View {
        RoundedRectangle(cornerRadius: 28, style: .continuous)
            .fill(Color.white.opacity(0.05))
            .overlay(
                RadialGradient(
                    colors: [Color.white.opacity(0.18), Color.clear],
                    center: .topTrailing,
                    startRadius: 2,
                    endRadius: 70
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 1)
                    .padding(1)
            )
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(Color.white.opacity(0.24), lineWidth: 1)
                    .padding(1)
                    .mask(alignment: .top) {
                        Rectangle().frame(height: 18)
                    }
            }
            .shadow(color: Color.black.opacity(0.5), radius: 24, y: 10)
    }
}

struct EquipmentIconGrid: View {
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Watch equipment icons")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.white)
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(EquipmentIcon.allCases, id: \.self) { icon in
                        VStack(spacing: 4) {
                            EquipmentIconView(icon: icon, size: 28, showsTile: true)
                                .scaleEffect(0.42)
                                .frame(width: 40, height: 40)
                            Text(icon.displayName)
                                .font(.system(size: 8, weight: .medium))
                                .foregroundStyle(WatchTheme.mute)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                    }
                }
                HStack(spacing: 4) {
                    ForEach(EquipmentIcon.allCases, id: \.self) { icon in
                        EquipmentIconView(icon: icon, size: 24)
                    }
                }
                HStack(spacing: 4) {
                    ForEach(EquipmentIcon.allCases, id: \.self) { icon in
                        EquipmentIconView(icon: icon, size: 14)
                    }
                }
            }
            .padding(8)
        }
        .background(Color.black)
    }
}
