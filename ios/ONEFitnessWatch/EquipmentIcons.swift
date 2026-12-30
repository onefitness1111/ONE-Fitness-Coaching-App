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
                        .frame(width: 18, height: 18)
                        .accessibilityLabel(icon.accessibilityLabel)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
        }
    }
}

/// Pure white / light-gray line art. No gold accents.
struct EquipmentGlyph: View {
    let icon: EquipmentIcon

    var body: some View {
        Canvas { context, size in
            let stroke = WatchTheme.accent
            let line = StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round)
            switch icon {
            case .barbell, .ezBar:
                drawBar(context, size: size, ez: icon == .ezBar, stroke: stroke, line: line)
            case .dumbbell:
                drawDumbbell(context, size: size, stroke: stroke, line: line)
            case .kettlebell:
                drawKettlebell(context, size: size, stroke: stroke, line: line)
            case .bench:
                drawBench(context, size: size, stroke: stroke, line: line)
            case .cableMachine:
                drawCable(context, size: size, stroke: stroke, line: line)
            case .step:
                drawStep(context, size: size, stroke: stroke, line: line)
            case .pullUpBar:
                drawPullUp(context, size: size, stroke: stroke, line: line)
            case .squatRack:
                drawRack(context, size: size, stroke: stroke, line: line)
            case .smithMachine:
                drawSmith(context, size: size, stroke: stroke, line: line)
            case .selectorizedMachine:
                drawMachine(context, size: size, stroke: stroke, line: line)
            case .resistanceBand:
                drawBand(context, size: size, stroke: stroke, line: line)
            case .medicineBall:
                drawBall(context, size: size, stroke: stroke, line: line)
            case .plate:
                drawPlate(context, size: size, stroke: stroke, line: line)
            case .trx:
                drawTRX(context, size: size, stroke: stroke, line: line)
            case .boxing:
                drawBoxing(context, size: size, stroke: stroke, line: line)
            case .mat:
                drawMat(context, size: size, stroke: stroke, line: line)
            case .treadmill:
                drawTreadmill(context, size: size, stroke: stroke, line: line)
            case .bike:
                drawBike(context, size: size, stroke: stroke, line: line)
            case .rower:
                drawRower(context, size: size, stroke: stroke, line: line)
            }
        }
        .accessibilityHidden(true)
    }

    private func drawBar(_ context: GraphicsContext, size: CGSize, ez: Bool, stroke: Color, line: StrokeStyle) {
        var bar = Path()
        if ez {
            bar.move(to: CGPoint(x: 2, y: size.height * 0.55))
            bar.addLine(to: CGPoint(x: size.width * 0.28, y: size.height * 0.38))
            bar.addLine(to: CGPoint(x: size.width * 0.50, y: size.height * 0.55))
            bar.addLine(to: CGPoint(x: size.width * 0.72, y: size.height * 0.38))
            bar.addLine(to: CGPoint(x: size.width - 2, y: size.height * 0.55))
        } else {
            bar.move(to: CGPoint(x: 2, y: size.height * 0.5))
            bar.addLine(to: CGPoint(x: size.width - 2, y: size.height * 0.5))
        }
        context.stroke(bar, with: .color(stroke), style: line)
        for x in [size.width * 0.12, size.width * 0.78] {
            let plate = Path(roundedRect: CGRect(x: x, y: size.height * 0.18, width: 2.6, height: size.height * 0.64), cornerSize: CGSize(width: 0.8, height: 0.8))
            context.stroke(plate, with: .color(stroke), style: line)
        }
        for x in [size.width * 0.22, size.width * 0.70] {
            let plate = Path(roundedRect: CGRect(x: x, y: size.height * 0.26, width: 2.2, height: size.height * 0.48), cornerSize: CGSize(width: 0.8, height: 0.8))
            context.stroke(plate, with: .color(stroke), style: line)
        }
    }

    private func drawDumbbell(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        var bar = Path()
        bar.move(to: CGPoint(x: 4, y: size.height * 0.5))
        bar.addLine(to: CGPoint(x: size.width - 4, y: size.height * 0.5))
        context.stroke(bar, with: .color(stroke), style: line)
        for x in [3.0, size.width - 6.2] {
            let head = Path(roundedRect: CGRect(x: x, y: size.height * 0.28, width: 3.4, height: size.height * 0.44), cornerSize: CGSize(width: 1, height: 1))
            context.stroke(head, with: .color(stroke), style: line)
        }
    }

    private func drawKettlebell(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        let body = Path(ellipseIn: CGRect(x: size.width * 0.22, y: size.height * 0.38, width: size.width * 0.56, height: size.height * 0.50))
        context.stroke(body, with: .color(stroke), style: line)
        var handle = Path()
        handle.addArc(center: CGPoint(x: size.width * 0.50, y: size.height * 0.40), radius: size.width * 0.18, startAngle: .degrees(200), endAngle: .degrees(340), clockwise: false)
        context.stroke(handle, with: .color(stroke), style: line)
    }

    private func drawBench(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        let pad = Path(roundedRect: CGRect(x: 1.5, y: size.height * 0.34, width: size.width - 3, height: size.height * 0.18), cornerSize: CGSize(width: 1.5, height: 1.5))
        context.stroke(pad, with: .color(stroke), style: line)
        var legs = Path()
        legs.move(to: CGPoint(x: size.width * 0.22, y: size.height * 0.52))
        legs.addLine(to: CGPoint(x: size.width * 0.18, y: size.height * 0.86))
        legs.move(to: CGPoint(x: size.width * 0.78, y: size.height * 0.52))
        legs.addLine(to: CGPoint(x: size.width * 0.82, y: size.height * 0.86))
        legs.move(to: CGPoint(x: size.width * 0.12, y: size.height * 0.86))
        legs.addLine(to: CGPoint(x: size.width * 0.28, y: size.height * 0.86))
        legs.move(to: CGPoint(x: size.width * 0.72, y: size.height * 0.86))
        legs.addLine(to: CGPoint(x: size.width * 0.88, y: size.height * 0.86))
        context.stroke(legs, with: .color(stroke), style: line)
    }

    private func drawCable(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        let tower = Path(roundedRect: CGRect(x: size.width * 0.12, y: 1.5, width: size.width * 0.34, height: size.height - 3), cornerSize: CGSize(width: 1.5, height: 1.5))
        context.stroke(tower, with: .color(stroke), style: line)
        context.stroke(Path(ellipseIn: CGRect(x: size.width * 0.40, y: size.height * 0.16, width: 4.5, height: 4.5)), with: .color(stroke), style: line)
        var cable = Path()
        cable.move(to: CGPoint(x: size.width * 0.52, y: size.height * 0.28))
        cable.addLine(to: CGPoint(x: size.width * 0.84, y: size.height * 0.70))
        context.stroke(cable, with: .color(stroke), style: line)
        var handle = Path()
        handle.move(to: CGPoint(x: size.width * 0.74, y: size.height * 0.70))
        handle.addLine(to: CGPoint(x: size.width * 0.94, y: size.height * 0.70))
        context.stroke(handle, with: .color(stroke), style: line)
    }

    private func drawStep(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        let box = Path(roundedRect: CGRect(x: 3, y: size.height * 0.38, width: size.width - 6, height: size.height * 0.42), cornerSize: CGSize(width: 1.5, height: 1.5))
        context.stroke(box, with: .color(stroke), style: line)
    }

    private func drawPullUp(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        var bar = Path()
        bar.move(to: CGPoint(x: 2, y: size.height * 0.28))
        bar.addLine(to: CGPoint(x: size.width - 2, y: size.height * 0.28))
        context.stroke(bar, with: .color(stroke), style: line)
        var posts = Path()
        posts.move(to: CGPoint(x: 3, y: size.height * 0.28))
        posts.addLine(to: CGPoint(x: 3, y: size.height * 0.82))
        posts.move(to: CGPoint(x: size.width - 3, y: size.height * 0.28))
        posts.addLine(to: CGPoint(x: size.width - 3, y: size.height * 0.82))
        context.stroke(posts, with: .color(stroke), style: line)
    }

    private func drawRack(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        var posts = Path()
        posts.move(to: CGPoint(x: 4, y: 2))
        posts.addLine(to: CGPoint(x: 4, y: size.height - 2))
        posts.move(to: CGPoint(x: size.width - 4, y: 2))
        posts.addLine(to: CGPoint(x: size.width - 4, y: size.height - 2))
        context.stroke(posts, with: .color(stroke), style: line)
        var bar = Path()
        bar.move(to: CGPoint(x: 2, y: size.height * 0.38))
        bar.addLine(to: CGPoint(x: size.width - 2, y: size.height * 0.38))
        context.stroke(bar, with: .color(stroke), style: line)
    }

    private func drawSmith(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        drawRack(context, size: size, stroke: stroke, line: line)
        var rails = Path()
        rails.move(to: CGPoint(x: 7, y: 3))
        rails.addLine(to: CGPoint(x: 7, y: size.height - 3))
        rails.move(to: CGPoint(x: size.width - 7, y: 3))
        rails.addLine(to: CGPoint(x: size.width - 7, y: size.height - 3))
        context.stroke(rails, with: .color(stroke), style: line)
    }

    private func drawMachine(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        let body = Path(roundedRect: CGRect(x: 3, y: 3, width: size.width - 6, height: size.height - 6), cornerSize: CGSize(width: 2, height: 2))
        context.stroke(body, with: .color(stroke), style: line)
        var seat = Path()
        seat.move(to: CGPoint(x: 5, y: size.height * 0.62))
        seat.addLine(to: CGPoint(x: size.width * 0.55, y: size.height * 0.62))
        context.stroke(seat, with: .color(stroke), style: line)
    }

    private func drawBand(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        context.stroke(Path(ellipseIn: CGRect(x: 3, y: size.height * 0.28, width: size.width - 6, height: size.height * 0.44)), with: .color(stroke), style: line)
        context.stroke(Path(ellipseIn: CGRect(x: 6, y: size.height * 0.38, width: size.width - 12, height: size.height * 0.24)), with: .color(stroke), style: line)
    }

    private func drawBall(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        context.stroke(Path(ellipseIn: CGRect(x: 3, y: 3, width: size.width - 6, height: size.height - 6)), with: .color(stroke), style: line)
        context.stroke(Path(ellipseIn: CGRect(x: size.width * 0.38, y: size.height * 0.38, width: size.width * 0.24, height: size.height * 0.24)), with: .color(stroke), style: line)
    }

    private func drawPlate(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        context.stroke(Path(ellipseIn: CGRect(x: 2, y: 2, width: size.width - 4, height: size.height - 4)), with: .color(stroke), style: line)
        context.stroke(Path(ellipseIn: CGRect(x: size.width * 0.36, y: size.height * 0.36, width: size.width * 0.28, height: size.height * 0.28)), with: .color(stroke), style: line)
    }

    private func drawTRX(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        var straps = Path()
        straps.move(to: CGPoint(x: size.width * 0.50, y: 2))
        straps.addLine(to: CGPoint(x: size.width * 0.28, y: size.height * 0.55))
        straps.move(to: CGPoint(x: size.width * 0.50, y: 2))
        straps.addLine(to: CGPoint(x: size.width * 0.72, y: size.height * 0.55))
        context.stroke(straps, with: .color(stroke), style: line)
        context.stroke(Path(ellipseIn: CGRect(x: size.width * 0.18, y: size.height * 0.55, width: 5, height: 5)), with: .color(stroke), style: line)
        context.stroke(Path(ellipseIn: CGRect(x: size.width * 0.64, y: size.height * 0.55, width: 5, height: 5)), with: .color(stroke), style: line)
    }

    private func drawBoxing(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        let glove = Path(roundedRect: CGRect(x: 3, y: 4, width: size.width * 0.62, height: size.height * 0.62), cornerSize: CGSize(width: 4, height: 4))
        context.stroke(glove, with: .color(stroke), style: line)
        var cuff = Path()
        cuff.move(to: CGPoint(x: size.width * 0.28, y: size.height * 0.66))
        cuff.addLine(to: CGPoint(x: size.width * 0.28, y: size.height - 2))
        context.stroke(cuff, with: .color(stroke), style: line)
    }

    private func drawMat(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        let mat = Path(roundedRect: CGRect(x: 2, y: size.height * 0.32, width: size.width - 4, height: size.height * 0.40), cornerSize: CGSize(width: 2, height: 2))
        context.stroke(mat, with: .color(stroke), style: line)
        var fold = Path()
        fold.move(to: CGPoint(x: 4, y: size.height * 0.52))
        fold.addLine(to: CGPoint(x: size.width - 4, y: size.height * 0.52))
        context.stroke(fold, with: .color(stroke), style: line)
    }

    private func drawTreadmill(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        var deck = Path()
        deck.move(to: CGPoint(x: 2, y: size.height * 0.70))
        deck.addLine(to: CGPoint(x: size.width - 2, y: size.height * 0.70))
        context.stroke(deck, with: .color(stroke), style: line)
        var rail = Path()
        rail.move(to: CGPoint(x: size.width * 0.22, y: size.height * 0.70))
        rail.addLine(to: CGPoint(x: size.width * 0.22, y: size.height * 0.28))
        rail.addLine(to: CGPoint(x: size.width * 0.70, y: size.height * 0.28))
        context.stroke(rail, with: .color(stroke), style: line)
    }

    private func drawBike(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        context.stroke(Path(ellipseIn: CGRect(x: 2, y: size.height * 0.42, width: 7, height: 7)), with: .color(stroke), style: line)
        context.stroke(Path(ellipseIn: CGRect(x: size.width - 9, y: size.height * 0.42, width: 7, height: 7)), with: .color(stroke), style: line)
        var frame = Path()
        frame.move(to: CGPoint(x: 5.5, y: size.height * 0.55))
        frame.addLine(to: CGPoint(x: size.width * 0.48, y: size.height * 0.32))
        frame.addLine(to: CGPoint(x: size.width - 5.5, y: size.height * 0.55))
        context.stroke(frame, with: .color(stroke), style: line)
    }

    private func drawRower(_ context: GraphicsContext, size: CGSize, stroke: Color, line: StrokeStyle) {
        var rail = Path()
        rail.move(to: CGPoint(x: 2, y: size.height * 0.62))
        rail.addLine(to: CGPoint(x: size.width - 2, y: size.height * 0.62))
        context.stroke(rail, with: .color(stroke), style: line)
        context.stroke(Path(ellipseIn: CGRect(x: 2, y: size.height * 0.28, width: 7, height: 7)), with: .color(stroke), style: line)
        var seat = Path()
        seat.move(to: CGPoint(x: size.width * 0.48, y: size.height * 0.48))
        seat.addLine(to: CGPoint(x: size.width * 0.62, y: size.height * 0.48))
        context.stroke(seat, with: .color(stroke), style: line)
    }
}
