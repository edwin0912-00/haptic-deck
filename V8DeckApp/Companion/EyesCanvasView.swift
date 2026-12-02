import AppKit
import SwiftUI

// MARK: - Shared AppKit Touchpad & Force Touch Overlay

struct TrackpadPressureOverlay: NSViewRepresentable {
    var onTouchEvent: (_ normalizedPoint: CGPoint, _ pressure: Double, _ touching: Bool, _ isTap: Bool, _ isDoubleTap: Bool) -> Void

    func makeNSView(context: Context) -> PressureCaptureNSView {
        let view = PressureCaptureNSView()
        view.onTouchEvent = onTouchEvent
        return view
    }

    func updateNSView(_ nsView: PressureCaptureNSView, context: Context) {
        nsView.onTouchEvent = onTouchEvent
    }

    final class PressureCaptureNSView: NSView {
        var onTouchEvent: ((_ normalizedPoint: CGPoint, _ pressure: Double, _ touching: Bool, _ isTap: Bool, _ isDoubleTap: Bool) -> Void)?
        private var isPressed = false
        private var currentPressure: Double = 0.0
        private var downPoint: CGPoint = .zero
        private var downTimestamp: TimeInterval = 0

        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private func normalized(_ event: NSEvent) -> CGPoint {
            let loc = convert(event.locationInWindow, from: nil)
            let w = max(1.0, bounds.width)
            let h = max(1.0, bounds.height)
            let nx = min(1.0, max(0.0, loc.x / w))
            let ny = min(1.0, max(0.0, 1.0 - loc.y / h))
            return CGPoint(x: nx, y: ny)
        }

        override func mouseDown(with event: NSEvent) {
            isPressed = true
            downPoint = normalized(event)
            downTimestamp = event.timestamp
            let p = max(0.18, Double(event.pressure))
            currentPressure = p
            onTouchEvent?(downPoint, p, true, false, false)
        }

        override func mouseDragged(with event: NSEvent) {
            guard isPressed else { return }
            let pt = normalized(event)
            let p = max(currentPressure * 0.7, max(0.15, Double(event.pressure)))
            currentPressure = p
            onTouchEvent?(pt, p, true, false, false)
        }

        override func pressureChange(with event: NSEvent) {
            let pt = normalized(event)
            let p = min(1.0, max(0.0, Double(event.pressure) * (event.stage >= 2 ? 1.0 : 0.72)))
            currentPressure = p
            if isPressed || p > 0.05 {
                onTouchEvent?(pt, p, true, false, false)
            }
        }

        override func mouseUp(with event: NSEvent) {
            let pt = normalized(event)
            let dist = hypot(pt.x - downPoint.x, pt.y - downPoint.y)
            let dt = event.timestamp - downTimestamp
            let wasTap = dist < 0.04 && dt < 0.25 && currentPressure < 0.45
            let isDouble = wasTap && event.clickCount >= 2
            isPressed = false
            currentPressure = 0.0
            onTouchEvent?(pt, 0.0, false, wasTap, isDouble)
        }
    }
}

// MARK: - EyesCanvasView (60 FPS TimelineView + Canvas)

struct EyesCanvasView: View {
    @ObservedObject var companion: CompanionMode
    @State private var animator = EyeVisualAnimator()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            Canvas { ctx, size in
                let now = timeline.date.timeIntervalSinceReferenceDate
                animator.advance(now: now, target: companion.eyeCue, livePressure: companion.maxPressure)
                drawCompanionScene(ctx: &ctx, size: size, cue: animator.current, now: now, character: companion.character)
            }
        }
        .overlay(
            TrackpadPressureOverlay { pt, pressure, touching, isTap, isDoubleTap in
                companion.updateAppKitPressure(pressure, normalizedPoint: pt, touching: touching)
                if isDoubleTap {
                    companion.handle(event: .doubleTap(x: Float(pt.x)))
                } else if isTap {
                    companion.handle(event: .tap(x: Float(pt.x), pressure: max(0.2, pressure)))
                }
            }
        )
        .frame(height: 230)
        .background(Color(red: 0.04, green: 0.05, blue: 0.07))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
    }
}

private final class EyeVisualAnimator {
    var current = EyeCue()
    private var lastTime: TimeInterval = 0

    func advance(now: TimeInterval, target: EyeCue, livePressure: Double) {
        let dt = lastTime > 0 ? min(0.05, max(0.001, now - lastTime)) : 0.016
        lastTime = now
        let k = min(1.0, dt * 14.0)

        current.character = target.character
        current.stateLabel = target.stateLabel
        current.overlay = target.overlay
        current.openness += (target.openness - current.openness) * k
        current.tiltLeftDeg += (target.tiltLeftDeg - current.tiltLeftDeg) * k
        current.tiltRightDeg += (target.tiltRightDeg - current.tiltRightDeg) * k
        current.smile += (target.smile - current.smile) * k
        current.squint += (target.squint - current.squint) * k
        current.size += (target.size - current.size) * k
        current.glow += (max(target.glow, 0.55 + livePressure * 0.45) - current.glow) * k
        current.gazeX += (target.gazeX - current.gazeX) * k
        current.gazeY += (target.gazeY - current.gazeY) * k
        current.irisRadius += (target.irisRadius - current.irisRadius) * k
        current.ringAngleDeg += (target.ringAngleDeg - current.ringAngleDeg) * k
        current.browPlateDeg += (target.browPlateDeg - current.browPlateDeg) * k
        current.neckHeight += (target.neckHeight - current.neckHeight) * k
        current.pressurePulse += (max(target.pressurePulse, livePressure) - current.pressurePulse) * k
    }
}

private func drawCompanionScene(
    ctx: inout GraphicsContext,
    size: CGSize,
    cue: EyeCue,
    now: TimeInterval,
    character: CompanionCharacter
) {
    let w = size.width
    let h = size.height

    // Subtle dark visor grid
    var grid = Path()
    var x = 24.0
    while x < w {
        grid.move(to: CGPoint(x: x, y: 0))
        grid.addLine(to: CGPoint(x: x, y: h))
        x += 24.0
    }
    var y = 24.0
    while y < h {
        grid.move(to: CGPoint(x: 0, y: y))
        grid.addLine(to: CGPoint(x: w, y: y))
        y += 24.0
    }
    ctx.stroke(grid, with: .color(.white.opacity(0.035)), lineWidth: 1)

    switch character {
    case .eve:
        drawEveFace(ctx: &ctx, center: CGPoint(x: w * 0.5, y: h * 0.52), scale: min(w / 320, h / 180), cue: cue, now: now)
    case .walle:
        drawWalleFace(ctx: &ctx, center: CGPoint(x: w * 0.5, y: h * 0.54), scale: min(w / 320, h / 180), cue: cue, now: now)
    case .duo:
        // Left: WALL·E, Right: EVE
        var split = Path()
        split.move(to: CGPoint(x: w * 0.5, y: 18))
        split.addLine(to: CGPoint(x: w * 0.5, y: h - 18))
        ctx.stroke(split, with: .color(.white.opacity(0.09)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

        drawWalleFace(ctx: &ctx, center: CGPoint(x: w * 0.25, y: h * 0.54), scale: min(w / 520, h / 190), cue: cue, now: now)
        drawEveFace(ctx: &ctx, center: CGPoint(x: w * 0.75, y: h * 0.52), scale: min(w / 520, h / 190), cue: cue, now: now)

        if cue.stateLabel == "HAND HOLD" || cue.overlay == .blush {
            let pulse = 0.5 + 0.5 * sin(now * 6.0)
            let arcColor = Color(red: 0.35, green: 0.80, blue: 1.0).opacity(0.45 + 0.45 * pulse)
            var spark = Path()
            spark.move(to: CGPoint(x: w * 0.38, y: h * 0.62))
            spark.addQuadCurve(to: CGPoint(x: w * 0.62, y: h * 0.62), control: CGPoint(x: w * 0.50, y: h * 0.36 - cue.pressurePulse * 18))
            ctx.stroke(spark, with: .color(arcColor), lineWidth: 2.5)
        }
    }

    // HUD Status & Force Touch Pressure Meter
    ctx.draw(
        Text("\(character.rawValue) · \(cue.stateLabel)")
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundColor(Color(red: 0.35, green: 0.78, blue: 1.0)),
        at: CGPoint(x: 12, y: 14),
        anchor: .leading
    )
    let pct = Int((cue.pressurePulse * 100).rounded())
    ctx.draw(
        Text("FORCE \(pct)%")
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundColor(pct >= 45 ? .orange : .white.opacity(0.55)),
        at: CGPoint(x: w - 12, y: 14),
        anchor: .trailing
    )

    // Bottom interactive touch hint
    ctx.draw(
        Text("Tap · Stroke · Hold 2 Fingers · Force Press Glass")
            .font(.system(size: 10, design: .monospaced))
            .foregroundColor(.white.opacity(0.35)),
        at: CGPoint(x: w * 0.5, y: h - 12),
        anchor: .center
    )
}

// MARK: - EVE LED Eyes (#59C8FF)

private func drawEveFace(
    ctx: inout GraphicsContext,
    center: CGPoint,
    scale: Double,
    cue: EyeCue,
    now: TimeInterval
) {
    let eveCyan = Color(red: 0.349, green: 0.784, blue: 1.0) // #59C8FF
    let breath = 0.92 + 0.08 * sin(now * 1.6)
    let glowAlpha = min(1.0, cue.glow * breath)

    // Visor silhouette
    let visorRect = CGRect(
        x: center.x - 110 * scale,
        y: center.y - 54 * scale,
        width: 220 * scale,
        height: 108 * scale
    )
    let visor = Path(roundedRect: visorRect, cornerRadius: 48 * scale)
    ctx.fill(visor, with: .color(Color.black.opacity(0.75)))
    ctx.stroke(visor, with: .color(eveCyan.opacity(0.22 + cue.pressurePulse * 0.45)), lineWidth: 1.5 + cue.pressurePulse * 2.0)

    // Pressure aura ring when pressing glass
    if cue.pressurePulse > 0.06 {
        let aura = visorRect.insetBy(dx: -6 * cue.pressurePulse * scale, dy: -6 * cue.pressurePulse * scale)
        ctx.stroke(
            Path(roundedRect: aura, cornerRadius: 52 * scale),
            with: .color(eveCyan.opacity(0.35 * cue.pressurePulse)),
            lineWidth: 3.0
        )
    }

    let eyeOffsetX = 44.0 * scale
    let gx = cue.gazeX * 16.0 * scale
    let gy = cue.gazeY * 10.0 * scale

    for isLeft in [true, false] {
        let ex = center.x + (isLeft ? -eyeOffsetX : eyeOffsetX) + gx
        let ey = center.y + gy
        let tilt = (isLeft ? cue.tiltLeftDeg : cue.tiltRightDeg) * .pi / 180.0
        let eyeW = 46.0 * cue.size * scale
        let eyeH = max(4.0, 32.0 * cue.openness * (1.0 - cue.squint * 0.45) * cue.size * scale)

        var eyeCtx = ctx
        eyeCtx.translateBy(x: ex, y: ey)
        eyeCtx.rotate(by: Angle(radians: tilt))

        if cue.smile > 0.55 {
            // Happy ^ ^ LED arc
            var arc = Path()
            let r = eyeW * 0.46
            arc.move(to: CGPoint(x: -r, y: 6 * scale))
            arc.addQuadCurve(
                to: CGPoint(x: r, y: 6 * scale),
                control: CGPoint(x: 0, y: -r * (0.65 + cue.smile * 0.45))
            )
            eyeCtx.stroke(arc, with: .color(eveCyan.opacity(glowAlpha * 0.32)), style: StrokeStyle(lineWidth: 11 * scale, lineCap: .round))
            eyeCtx.stroke(arc, with: .color(eveCyan.opacity(glowAlpha)), style: StrokeStyle(lineWidth: 5.5 * scale, lineCap: .round))
        } else {
            // Classic glowing cyan oval LED
            let rect = CGRect(x: -eyeW * 0.5, y: -eyeH * 0.5, width: eyeW, height: eyeH)
            let oval = Path(ellipseIn: rect)
            eyeCtx.fill(Path(ellipseIn: rect.insetBy(dx: -5 * scale, dy: -5 * scale)), with: .color(eveCyan.opacity(0.22 * glowAlpha)))
            eyeCtx.fill(oval, with: .color(eveCyan.opacity(glowAlpha)))

            // Subtle scanline slats
            if cue.overlay == .scanline {
                let scanOffset = sin(now * 4.5) * eyeW * 0.35
                var bar = Path()
                bar.move(to: CGPoint(x: scanOffset, y: -eyeH * 0.5))
                bar.addLine(to: CGPoint(x: scanOffset, y: eyeH * 0.5))
                eyeCtx.stroke(bar, with: .color(.white.opacity(0.85)), lineWidth: 2.0)
            }
        }

        // Crosshair targeting reticle (Directive / Plasma Cannon)
        if cue.overlay == .crosshair && !isLeft {
            let cr = 22.0 * scale
            let ring = Path(ellipseIn: CGRect(x: -cr, y: -cr, width: cr * 2, height: cr * 2))
            eyeCtx.stroke(ring, with: .color(.red.opacity(0.85)), lineWidth: 1.5)
            var cross = Path()
            cross.move(to: CGPoint(x: -cr * 1.25, y: 0)); cross.addLine(to: CGPoint(x: cr * 1.25, y: 0))
            cross.move(to: CGPoint(x: 0, y: -cr * 1.25)); cross.addLine(to: CGPoint(x: 0, y: cr * 1.25))
            eyeCtx.stroke(cross, with: .color(.red.opacity(0.85)), lineWidth: 1.2)
        }
    }

    // Plant indicator pulsing green LED
    if cue.overlay == .plantDot {
        let pulse = 0.45 + 0.55 * sin(now * 2.5)
        let dotRect = CGRect(x: center.x - 5 * scale, y: center.y + 34 * scale, width: 10 * scale, height: 10 * scale)
        ctx.fill(Path(ellipseIn: dotRect), with: .color(Color.green.opacity(pulse)))
    }
}

// MARK: - WALL·E Binocular Mechanical Lenses

private func drawWalleFace(
    ctx: inout GraphicsContext,
    center: CGPoint,
    scale: Double,
    cue: EyeCue,
    now: TimeInterval
) {
    let warmBrass = Color(red: 0.92, green: 0.72, blue: 0.32)
    let steel = Color(white: 0.62)
    let neckLift = (1.0 - cue.neckHeight) * 26.0 * scale
    let jitter = cue.pressurePulse > 0.45 ? sin(now * 58.0) * 2.2 * cue.pressurePulse : 0.0
    let baseCenter = CGPoint(x: center.x + jitter, y: center.y + neckLift)

    // Cube hide mode
    if cue.overlay == .cube && cue.neckHeight < 0.15 {
        let box = CGRect(x: center.x - 68 * scale, y: center.y - 36 * scale, width: 136 * scale, height: 82 * scale)
        ctx.fill(Path(roundedRect: box, cornerRadius: 6), with: .color(warmBrass.opacity(0.28)))
        ctx.stroke(Path(roundedRect: box, cornerRadius: 6), with: .color(warmBrass), lineWidth: 2)
        ctx.draw(Text("CUBE MODE").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundColor(warmBrass), at: center)
        return
    }

    // Neck stalk
    var stalk = Path()
    stalk.move(to: CGPoint(x: baseCenter.x, y: baseCenter.y + 18 * scale))
    stalk.addLine(to: CGPoint(x: center.x, y: center.y + 62 * scale))
    ctx.stroke(stalk, with: .color(steel.opacity(0.55)), lineWidth: 10 * scale)

    let eyeOffsetX = 48.0 * scale
    let gx = cue.gazeX * 10.0 * scale
    let gy = cue.gazeY * 8.0 * scale

    for isLeft in [true, false] {
        let ex = baseCenter.x + (isLeft ? -eyeOffsetX : eyeOffsetX) + gx
        let ey = baseCenter.y + gy
        let tilt = (isLeft ? cue.tiltLeftDeg : cue.tiltRightDeg) * .pi / 180.0
        let lensR = 36.0 * scale

        var lensCtx = ctx
        lensCtx.translateBy(x: ex, y: ey)
        lensCtx.rotate(by: Angle(radians: tilt))

        // Outer binocular housing
        let housingRect = CGRect(x: -lensR, y: -lensR * 0.88, width: lensR * 2, height: lensR * 1.76)
        let housing = Path(roundedRect: housingRect, cornerRadius: lensR * 0.65)
        lensCtx.fill(housing, with: .color(Color(white: 0.16)))
        lensCtx.stroke(housing, with: .color(warmBrass.opacity(0.85)), lineWidth: 2.5 * scale)

        // Rotating focus gear ring
        let ringR = lensR * 0.72
        let ringRect = CGRect(x: -ringR, y: -ringR, width: ringR * 2, height: ringR * 2)
        let ringAngle = cue.ringAngleDeg * .pi / 180.0
        lensCtx.stroke(Path(ellipseIn: ringRect), with: .color(steel.opacity(0.6)), lineWidth: 1.5)
        for tick in 0..<6 {
            let a = ringAngle + Double(tick) * .pi / 3.0
            var tp = Path()
            tp.move(to: CGPoint(x: cos(a) * (ringR - 3 * scale), y: sin(a) * (ringR - 3 * scale)))
            tp.addLine(to: CGPoint(x: cos(a) * (ringR + 3 * scale), y: sin(a) * (ringR + 3 * scale)))
            lensCtx.stroke(tp, with: .color(warmBrass), lineWidth: 1.6)
        }

        // Iris aperture
        let irisR = max(5.0, lensR * 0.48 * cue.irisRadius * max(0.15, cue.openness))
        let irisRect = CGRect(x: -irisR, y: -irisR, width: irisR * 2, height: irisR * 2)
        lensCtx.fill(Path(ellipseIn: irisRect), with: .color(Color(red: 0.18, green: 0.32, blue: 0.46)))
        lensCtx.stroke(Path(ellipseIn: irisRect), with: .color(Color(red: 0.48, green: 0.80, blue: 1.0).opacity(cue.glow)), lineWidth: 1.8)

        // Lens specular glint
        let glintR = max(2.5, irisR * 0.30)
        lensCtx.fill(
            Path(ellipseIn: CGRect(x: -irisR * 0.42, y: -irisR * 0.45, width: glintR, height: glintR)),
            with: .color(.white.opacity(0.85))
        )

        // Brow plate
        let browTilt = (isLeft ? 1.0 : -1.0) * cue.browPlateDeg * .pi / 180.0
        var browCtx = lensCtx
        browCtx.translateBy(x: 0, y: -lensR * 0.85)
        browCtx.rotate(by: Angle(radians: browTilt))
        let browRect = CGRect(x: -lensR * 0.88, y: -4 * scale, width: lensR * 1.76, height: 8 * scale)
        browCtx.fill(Path(roundedRect: browRect, cornerRadius: 3), with: .color(warmBrass))

        // Shy blush cheeks
        if cue.overlay == .blush {
            let blushRect = CGRect(x: -10 * scale, y: lensR * 0.65, width: 20 * scale, height: 8 * scale)
            lensCtx.fill(Path(ellipseIn: blushRect), with: .color(Color.pink.opacity(0.55)))
        }
    }

    // Solar battery indicator
    if cue.overlay == .sun {
        let barW = 76.0 * scale
        let barRect = CGRect(x: center.x - barW * 0.5, y: center.y + 44 * scale, width: barW, height: 9 * scale)
        ctx.stroke(Path(roundedRect: barRect, cornerRadius: 3), with: .color(.yellow.opacity(0.8)), lineWidth: 1.2)
        let fillRect = CGRect(x: barRect.minX + 2, y: barRect.minY + 2, width: max(4, (barW - 4) * cue.glow), height: barRect.height - 4)
        ctx.fill(Path(roundedRect: fillRect, cornerRadius: 2), with: .color(cue.glow < 0.35 ? .red : .green))
    }
}
