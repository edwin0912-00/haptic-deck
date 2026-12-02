import SwiftUI

struct EngineCanvasView: View {
    @ObservedObject var controller: HapticDeckController
    var compact: Bool = false
    @State private var visualState = VisualSimState()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            Canvas { ctx, size in
                let tele = controller.snapshotTelemetry()
                visualState.advance(
                    now: timeline.date.timeIntervalSinceReferenceDate,
                    running: controller.running && !controller.activeLabel.hasPrefix("PRESET:"),
                    spec: controller.selectedEngine,
                    tele: tele
                )
                drawScene(
                    ctx: &ctx,
                    size: size,
                    spec: controller.selectedEngine,
                    running: controller.running,
                    compact: compact,
                    sim: visualState,
                    tele: tele
                )
            }
        }
        .frame(height: compact ? 136 : 228)
        .background(Color(red: 0.05, green: 0.06, blue: 0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }
}

private final class VisualSimState {
    var crankDeg: Double = 0
    var lastTime: TimeInterval = 0
    var lastFiringIdx: Int = -1
    var flashHeat: [Double] = Array(repeating: 0, count: 16)
    var wave: [Double] = Array(repeating: 0, count: 96)
    var waveIdx: Int = 0
    var shiftGlow: Double = 0
    var popGlow: Double = 0

    func advance(now: TimeInterval, running: Bool, spec: EngineProfile, tele: LiveTelemetry) {
        let dt = lastTime > 0 ? min(0.05, max(0.001, now - lastTime)) : 0.016
        lastTime = now

        if running {
            let visualRpm = min(2600, max(60, tele.rpm * 0.48 + (tele.fsmState == .cranking ? 40 : 220)))
            crankDeg = (crankDeg + visualRpm * 6 * dt).truncatingRemainder(dividingBy: 720)
            if tele.firingIdx >= 0 && tele.firingIdx != lastFiringIdx {
                lastFiringIdx = tele.firingIdx
                flashHeat[tele.firingIdx % max(1, spec.firingDeg.count)] = 1.0
            }
            if tele.shiftFlash { shiftGlow = 1.0 }
            if tele.overrunPop { popGlow = 1.0 }
        }
        shiftGlow = max(0, shiftGlow - dt * 4.0)
        popGlow = max(0, popGlow - dt * 5.0)
        for i in 0..<flashHeat.count {
            flashHeat[i] = max(0, flashHeat[i] - dt * 6.5)
        }
        let pulse = (running && lastFiringIdx >= 0) ? flashHeat[lastFiringIdx % max(1, spec.firingDeg.count)] : 0
        let amp = 0.35 + 0.45 * tele.gas + 0.25 * tele.boostPressure
        let sample = running
            ? sin(crankDeg * .pi / 180.0 * Double(spec.cylinders) * 0.5) * amp + pulse * 0.45 + popGlow * 0.5
            : 0
        wave[waveIdx % wave.count] = sample
        waveIdx += 1
    }
}

private func drawScene(
    ctx: inout GraphicsContext,
    size: CGSize,
    spec: EngineProfile,
    running: Bool,
    compact: Bool,
    sim: VisualSimState,
    tele: LiveTelemetry
) {
    let w = size.width
    let h = size.height
    let deg2rad = Double.pi / 180.0

    var grid = Path()
    var gx = 20.0
    while gx < w {
        grid.move(to: CGPoint(x: gx, y: 0)); grid.addLine(to: CGPoint(x: gx, y: h))
        gx += 24
    }
    var gy = 20.0
    while gy < h {
        grid.move(to: CGPoint(x: 0, y: gy)); grid.addLine(to: CGPoint(x: w, y: gy))
        gy += 24
    }
    ctx.stroke(grid, with: .color(.white.opacity(0.05)), lineWidth: 1)

    let splitX = w * 0.58

    // Exhaust manifold bank glow strips
    if running && (tele.bankLeftHeat > 0.02 || tele.bankRightHeat > 0.02) {
        let lAlpha = min(0.75, tele.bankLeftHeat + sim.popGlow * 0.4)
        let rAlpha = min(0.75, tele.bankRightHeat + sim.popGlow * 0.4)
        ctx.fill(Path(CGRect(x: 6, y: h * 0.3, width: 4, height: h * 0.4)), with: .color(.orange.opacity(lAlpha)))
        ctx.fill(Path(CGRect(x: splitX - 10, y: h * 0.3, width: 4, height: h * 0.4)), with: .color(.orange.opacity(rAlpha)))
    }

    switch spec.layout {
    case .rotary:
        drawRotary(ctx: &ctx, cx: splitX * 0.5, cy: h * 0.55, r: min(splitX, h) * 0.34, crankDeg: sim.crankDeg, heat: sim.flashHeat[0], running: running)
    case .inline:
        drawInline(ctx: &ctx, width: splitX, height: h, spec: spec, crankDeg: sim.crankDeg, heat: sim.flashHeat, running: running, deg2rad: deg2rad)
    case .v, .boxer, .w:
        drawVOrW(ctx: &ctx, cx: splitX * 0.5, cy: h * 0.58, scale: min(splitX * 0.42, h * 0.41), spec: spec, crankDeg: sim.crankDeg, heat: sim.flashHeat, running: running, deg2rad: deg2rad)
    }

    ctx.draw(
        Text("\(spec.shortName.uppercased()) · G\(tele.gear) · \(tele.fsmState.rawValue)")
            .font(.system(size: compact ? 9.5 : 11, weight: .semibold, design: .monospaced))
            .foregroundColor(.white.opacity(0.88)),
        at: CGPoint(x: 12, y: 14),
        anchor: .leading
    )
    if !compact {
        ctx.draw(
            Text(spec.intervalLabel)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(running ? .orange : .white.opacity(0.45)),
            at: CGPoint(x: 12, y: 28),
            anchor: .leading
        )
    }

    if sim.shiftGlow > 0.05 {
        ctx.draw(
            Text("SHIFT")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(.cyan.opacity(sim.shiftGlow)),
            at: CGPoint(x: splitX - 14, y: 14),
            anchor: .trailing
        )
    }

    var divider = Path()
    divider.move(to: CGPoint(x: splitX, y: 10))
    divider.addLine(to: CGPoint(x: splitX, y: h - 10))
    ctx.stroke(divider, with: .color(.white.opacity(0.12)), lineWidth: 1)

    let wheelCx = splitX + (w - splitX) * 0.5
    let wheelCy = h * (compact ? 0.46 : 0.42)
    let wheelR = min((w - splitX) * 0.32, h * (compact ? 0.25 : 0.27))
    drawPhaseWheel(ctx: &ctx, cx: wheelCx, cy: wheelCy, r: wheelR, spec: spec, crankDeg: sim.crankDeg, heat: sim.flashHeat, running: running, compact: compact)

    if tele.boostPressure > 0.02 {
        let bw = (w - splitX - 24) * min(1, tele.boostPressure)
        ctx.fill(Path(CGRect(x: splitX + 12, y: 8, width: bw, height: 3)), with: .color(.cyan.opacity(0.85)))
    }

    let scopeX = splitX + 12
    let scopeY = h - (compact ? 18 : 26)
    let scopeW = w - splitX - 24
    var wp = Path()
    for i in 0..<sim.wave.count {
        let idx = (sim.waveIdx + i) % sim.wave.count
        let px = scopeX + Double(i) / Double(sim.wave.count - 1) * scopeW
        let py = scopeY - sim.wave[idx] * (compact ? 9 : 13)
        if i == 0 { wp.move(to: CGPoint(x: px, y: py)) }
        else { wp.addLine(to: CGPoint(x: px, y: py)) }
    }
    ctx.stroke(wp, with: .color(sim.popGlow > 0.1 ? .orange : (running ? .green : .white.opacity(0.2))), lineWidth: 1.6)
}

private func drawInline(ctx: inout GraphicsContext, width: Double, height: Double, spec: EngineProfile, crankDeg: Double, heat: [Double], running: Bool, deg2rad: Double) {
    let n = spec.cylinders
    let spacing = min(46.0, (width - 48) / Double(n))
    let startX = width * 0.5 - Double(n - 1) * spacing * 0.5
    let crankY = height * 0.78
    let crankR = min(13.0, height * 0.06)
    let rodLen = min(52.0, height * 0.24)
    let pistonW = min(24.0, spacing * 0.68)
    let pistonH = min(16.0, height * 0.08)
    let topY = crankY - rodLen - crankR - 18

    for i in 0..<n {
        let cx = startX + Double(i) * spacing
        let phase = (crankDeg - spec.firingDeg[i % spec.firingDeg.count]) * deg2rad
        let pinX = cx + sin(phase) * crankR
        let pinY = crankY - cos(phase) * crankR
        let pistonY = pinY - sqrt(max(80, rodLen * rodLen - pow(pinX - cx, 2)))

        let bore = CGRect(x: cx - pistonW / 2 - 2, y: topY, width: pistonW + 4, height: crankY - topY - 10)
        ctx.fill(Path(bore), with: .color(.white.opacity(0.04)))
        ctx.stroke(Path(bore), with: .color(.white.opacity(0.22)), lineWidth: 1.2)

        let hVal = running ? heat[i] : 0
        if hVal > 0.04 {
            let flame = CGRect(x: cx - pistonW / 2, y: topY + 1, width: pistonW, height: max(6, pistonY - topY))
            ctx.fill(Path(flame), with: .color(.orange.opacity(hVal * 0.85)))
        }

        var rod = Path()
        rod.move(to: CGPoint(x: cx, y: pistonY + pistonH * 0.5))
        rod.addLine(to: CGPoint(x: pinX, y: pinY))
        ctx.stroke(rod, with: .color(.gray.opacity(0.85)), lineWidth: 3)

        let pistonRect = CGRect(x: cx - pistonW / 2, y: pistonY, width: pistonW, height: pistonH)
        ctx.fill(Path(pistonRect), with: .color(hVal > 0.25 ? .orange : .white.opacity(0.88)))
        ctx.fill(Path(ellipseIn: CGRect(x: pinX - 3, y: pinY - 3, width: 6, height: 6)), with: .color(.orange))
    }
}

private func drawVOrW(ctx: inout GraphicsContext, cx: Double, cy: Double, scale: Double, spec: EngineProfile, crankDeg: Double, heat: [Double], running: Bool, deg2rad: Double) {
    let crankR = scale * 0.24
    let rodLen = scale * 0.72
    let pistonW = max(14.0, scale * 0.22)
    let pistonH = max(9.0, scale * 0.14)

    let bankAngles: [Double] = spec.layout == .boxer
        ? [-.pi / 2, .pi / 2]
        : spec.layout == .w
            ? [
                -(spec.bankAngleDeg * 0.5 + 7.5) * deg2rad,
                -(spec.bankAngleDeg * 0.5 - 7.5) * deg2rad,
                (spec.bankAngleDeg * 0.5 - 7.5) * deg2rad,
                (spec.bankAngleDeg * 0.5 + 7.5) * deg2rad,
            ]
            : [-(spec.bankAngleDeg * 0.5) * deg2rad, (spec.bankAngleDeg * 0.5) * deg2rad]

    let banksCount = bankAngles.count
    let cylsPerBank = max(1, Int((Double(spec.cylinders) / Double(banksCount)).rounded()))

    ctx.stroke(Path(ellipseIn: CGRect(x: cx - crankR - 8, y: cy - crankR - 8, width: (crankR + 8) * 2, height: (crankR + 8) * 2)), with: .color(.white.opacity(0.16)), lineWidth: 1.8)

    for b in 0..<banksCount {
        let angle = bankAngles[b]
        let ux = sin(angle)
        let uy = -cos(angle)
        let px = cos(angle)
        let py = sin(angle)
        let boreLen = crankR + rodLen + 20

        ctx.drawLayer { layerCtx in
            layerCtx.translateBy(x: cx, y: cy)
            layerCtx.rotate(by: Angle(radians: angle))
            let bore = CGRect(x: -pistonW / 2 - 2, y: -boreLen, width: pistonW + 4, height: boreLen - crankR * 0.5)
            layerCtx.fill(Path(bore), with: .color(.white.opacity(0.04)))
            layerCtx.stroke(Path(bore), with: .color(.white.opacity(0.22)), lineWidth: 1.2)
        }

        for k in stride(from: cylsPerBank - 1, through: 0, by: -1) {
            let cylIdx = (b + k * banksCount) % spec.firingDeg.count
            let alpha = k == 0 ? 1.0 : 0.35
            let theta = (crankDeg - spec.firingDeg[cylIdx]) * deg2rad - angle
            let pinX = cx + sin(theta + angle) * crankR
            let pinY = cy - cos(theta + angle) * crankR

            let relX = pinX - cx
            let relY = pinY - cy
            let along = relX * ux + relY * uy
            let perp = relX * px + relY * py
            let reach = along + sqrt(max(40, rodLen * rodLen - perp * perp))
            let pistX = cx + ux * reach
            let pistY = cy + uy * reach

            let hVal = running ? heat[cylIdx] : 0
            if hVal > 0.05 {
                ctx.drawLayer { layerCtx in
                    layerCtx.translateBy(x: cx, y: cy)
                    layerCtx.rotate(by: Angle(radians: angle))
                    let flame = CGRect(x: -pistonW / 2, y: -boreLen + 1, width: pistonW, height: max(6, boreLen - reach - 4))
                    layerCtx.fill(Path(flame), with: .color(.orange.opacity(hVal * alpha * 0.85)))
                }
            }

            var rod = Path()
            rod.move(to: CGPoint(x: pistX, y: pistY))
            rod.addLine(to: CGPoint(x: pinX, y: pinY))
            ctx.stroke(rod, with: .color(.gray.opacity(alpha)), lineWidth: k == 0 ? 2.8 : 1.5)

            ctx.drawLayer { layerCtx in
                layerCtx.translateBy(x: pistX, y: pistY)
                layerCtx.rotate(by: Angle(radians: angle))
                let pRect = CGRect(x: -pistonW / 2, y: -pistonH / 2, width: pistonW, height: pistonH)
                layerCtx.fill(Path(pRect), with: .color((hVal > 0.25 ? Color.orange : Color.white).opacity(0.9 * alpha)))
            }

            if k == 0 {
                var web = Path()
                web.move(to: CGPoint(x: cx, y: cy)); web.addLine(to: CGPoint(x: pinX, y: pinY))
                ctx.stroke(web, with: .color(.gray.opacity(0.7)), lineWidth: 2.2)
                ctx.fill(Path(ellipseIn: CGRect(x: pinX - 3, y: pinY - 3, width: 6, height: 6)), with: .color(.orange))
            }
        }
    }
    ctx.fill(Path(ellipseIn: CGRect(x: cx - 4, y: cy - 4, width: 8, height: 8)), with: .color(.white))
}

private func drawRotary(ctx: inout GraphicsContext, cx: Double, cy: Double, r: Double, crankDeg: Double, heat: Double, running: Bool) {
    let e = r * 0.16
    let R = r * 0.78
    var housing = Path()
    for a in stride(from: 0, through: 360, by: 4) {
        let rad = Double(a) * .pi / 180.0
        let x = cx + R * cos(rad) + e * cos(3 * rad)
        let y = cy + R * sin(rad) + e * sin(3 * rad)
        if a == 0 { housing.move(to: CGPoint(x: x, y: y)) }
        else { housing.addLine(to: CGPoint(x: x, y: y)) }
    }
    housing.closeSubpath()
    ctx.fill(housing, with: .color(.white.opacity(0.04)))
    ctx.stroke(housing, with: .color(.white.opacity(0.28)), lineWidth: 2)

    if running && heat > 0.04 {
        let fr = r * 0.45
        ctx.fill(Path(ellipseIn: CGRect(x: cx + R * 0.7 - fr * 0.5, y: cy - fr * 0.5, width: fr, height: fr)), with: .color(.orange.opacity(heat * 0.8)))
    }

    let eccAngle = crankDeg * .pi / 180.0
    let rcx = cx + cos(eccAngle) * (e * 0.8)
    let rcy = cy + sin(eccAngle) * (e * 0.8)
    ctx.drawLayer { layerCtx in
        layerCtx.translateBy(x: rcx, y: rcy)
        layerCtx.rotate(by: Angle(degrees: crankDeg / 3.0))
        var rotor = Path()
        let apexR = R * 0.88
        for i in 0..<3 {
            let a1 = Double(i * 120) * .pi / 180.0
            let a2 = Double((i + 1) * 120) * .pi / 180.0
            let mid = (Double(i) + 0.5) * 120.0 * .pi / 180.0
            let p1 = CGPoint(x: cos(a1) * apexR, y: sin(a1) * apexR)
            let p2 = CGPoint(x: cos(a2) * apexR, y: sin(a2) * apexR)
            let ctrl = CGPoint(x: cos(mid) * apexR * 0.72, y: sin(mid) * apexR * 0.72)
            if i == 0 { rotor.move(to: p1) }
            rotor.addQuadCurve(to: p2, control: ctrl)
        }
        rotor.closeSubpath()
        layerCtx.fill(rotor, with: .color(.white.opacity(0.22)))
        layerCtx.stroke(rotor, with: .color(.white.opacity(0.9)), lineWidth: 2)
    }
}

private func drawPhaseWheel(ctx: inout GraphicsContext, cx: Double, cy: Double, r: Double, spec: EngineProfile, crankDeg: Double, heat: [Double], running: Bool, compact: Bool) {
    ctx.stroke(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.16)), lineWidth: 2)

    for (idx, deg) in spec.firingDeg.enumerated() {
        let rad = (deg / 720.0) * .pi * 2.0 - .pi / 2.0
        let hVal = running ? heat[idx] : 0
        let inner = r - 5
        let outer = r + 5 + hVal * 5
        var tick = Path()
        tick.move(to: CGPoint(x: cx + cos(rad) * inner, y: cy + sin(rad) * inner))
        tick.addLine(to: CGPoint(x: cx + cos(rad) * outer, y: cy + sin(rad) * outer))
        ctx.stroke(tick, with: .color(hVal > 0.15 ? .orange : .orange.opacity(0.55)), lineWidth: hVal > 0.15 ? 3 : 1.5)
    }

    let nRad = (crankDeg / 720.0) * .pi * 2.0 - .pi / 2.0
    var needle = Path()
    needle.move(to: CGPoint(x: cx, y: cy))
    needle.addLine(to: CGPoint(x: cx + cos(nRad) * (r - 2), y: cy + sin(nRad) * (r - 2)))
    ctx.stroke(needle, with: .color(running ? .green : .white.opacity(0.35)), lineWidth: 2.2)

    if !compact {
        ctx.draw(Text("720° FIRING PHASE").font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundColor(.white.opacity(0.5)), at: CGPoint(x: cx, y: cy + r + 14), anchor: .center)
    }
}
