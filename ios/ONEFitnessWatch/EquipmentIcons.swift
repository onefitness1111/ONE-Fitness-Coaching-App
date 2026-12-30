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

struct EquipmentIconSheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Watch equipment icons")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Color.white)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(100), spacing: 16), count: 5), spacing: 18) {
                ForEach(EquipmentIcon.allCases, id: \.self) { icon in
                    VStack(spacing: 8) {
                        EquipmentIconView(icon: icon, size: 56, showsTile: true)
                        Text(icon.displayName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(WatchTheme.mute)
                    }
                }
            }
            HStack(spacing: 10) {
                ForEach(EquipmentIcon.allCases, id: \.self) { icon in
                    EquipmentIconView(icon: icon, size: 24)
                }
            }
            HStack(spacing: 10) {
                ForEach(EquipmentIcon.allCases, id: \.self) { icon in
                    EquipmentIconView(icon: icon, size: 14)
                }
            }
        }
        .padding(24)
        .background(Color.black)
    }
}

enum IconSheetExport {
    @MainActor
    static func write() {
        let renderer = ImageRenderer(content: EquipmentIconSheet())
        renderer.scale = 2
        guard let image = renderer.uiImage, let data = image.pngData() else { return }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("icons-sheet.png")
        try? data.write(to: url)
    }
}

struct EquipmentIconGrid: View {
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 5)

    private func iconRow(size: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(EquipmentIcon.allCases, id: \.self) { icon in
                    EquipmentIconView(icon: icon, size: size)
                }
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Watch equipment icons")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.white)
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(EquipmentIcon.allCases, id: \.self) { icon in
                        VStack(spacing: 2) {
                            EquipmentIconView(icon: icon, size: 16)
                                .frame(width: 28, height: 28)
                                .background(Color.white.opacity(0.05))
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Text(icon.displayName)
                                .font(.system(size: 7, weight: .medium))
                                .foregroundStyle(WatchTheme.mute)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                        }
                    }
                }
                iconRow(size: 24)
                iconRow(size: 14)
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)
        }
        .background(Color.black)
    }
}
