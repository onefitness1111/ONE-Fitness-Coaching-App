import SwiftUI

struct EquipmentIconRow: View {
    let icons: [EquipmentIcon]

    var body: some View {
        if icons.isEmpty {
            EmptyView()
        } else {
            HStack(spacing: 8) {
                ForEach(icons, id: \.self) { icon in
                    EquipmentGlyph(icon: icon)
                        .frame(width: 24, height: 24)
                        .accessibilityLabel(icon.accessibilityLabel)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
        }
    }
}

/// White line-art equipment pictures. Template SVGs, no gold.
struct EquipmentGlyph: View {
    let icon: EquipmentIcon

    var body: some View {
        Image(icon.rawValue)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .foregroundStyle(WatchTheme.accent)
            .accessibilityHidden(true)
    }
}
