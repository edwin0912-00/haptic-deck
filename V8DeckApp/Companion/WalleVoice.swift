import Foundation

// MARK: - WALL·E Voice & Recipes (Warm Servos 120–450 Hz, Buzz Formants, G-Major Bloom Chime)

enum WalleState: Equatable {
    case morningWake
    case whirrClick
    case wooaah
    case eh
    case treads(tiltNorm: Double)
    case compactTrash(pressure: Double)
    case tada
    case shy
    case cubeScare
    case solarChargeChime
    case lowBattery
}

enum WalleVoice {
    static func cue(
        label: String,
        openness: Double = 0.85,
        tiltLeft: Double = 0,
        tiltRight: Double = 0,
        smile: Double = 0.15,
        squint: Double = 0,
        glow: Double = 0.65,
        gazeX: Double = 0,
        gazeY: Double = 0,
        irisRadius: Double = 0.68,
        ringAngleDeg: Double = 0,
        browPlateDeg: Double = 0,
        neckHeight: Double = 0.85,
        overlay: EyeOverlay = .none,
        pressure: Double = 0
    ) -> EyeCue {
        EyeCue(
            character: .walle,
            stateLabel: label,
            openness: openness,
            tiltLeftDeg: tiltLeft,
            tiltRightDeg: tiltRight,
            smile: smile,
            squint: squint,
            size: 1.0,
            glow: min(1.0, glow + pressure * 0.25),
            gazeX: gazeX,
            gazeY: gazeY,
            irisRadius: irisRadius,
            ringAngleDeg: ringAngleDeg,
            browPlateDeg: browPlateDeg,
            neckHeight: neckHeight,
            overlay: overlay,
            pressurePulse: pressure
        )
    }

    static func utterance(
        for state: WalleState,
        maxPressure: Double,
        feltOnly: Bool,
        mood: CompanionMood
    ) -> Utterance {
        let pf = mood.pitchFactor
        let ts = mood.tempoScale
        let ls = min(1.0, mood.levelScale * (0.88 + maxPressure * 0.16))

        switch state {
        case .morningWake:
            return Utterance(
                name: "WALL·E Morning",
                speaker: .walle,
                segments: [
                    Seg(
                        dur: 0.45 * ts,
                        f1: .exp(120, 300),
                        amp2: 0.68,
                        level: .linear(0.55 * ls, 0.95 * ls),
                        timbre: .grit(ratio: 1.37, pulseMs: 16),
                        cue: cue(label: "WAKE", openness: 0.55, irisRadius: 0.45, ringAngleDeg: 45, neckHeight: 0.45, pressure: maxPressure)
                    ),
                    Seg(dur: 0.11, f1: .const(200), level: .const(0), timbre: .silence),
                    Seg(
                        dur: 0.16 * ts,
                        f1: .exp(240, 420),
                        amp2: 0.60,
                        level: .const(0.85 * ls),
                        timbre: .grit(ratio: 1.49, pulseMs: 12),
                        cue: cue(label: "FOCUS", openness: 0.92, irisRadius: 0.92, ringAngleDeg: 180, neckHeight: 0.92, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.014,
                        f1: .exp(900, 150),
                        level: .const(0.92),
                        timbre: .click,
                        cue: cue(label: "WHIRR-CLICK", openness: 0.95, irisRadius: 0.80, ringAngleDeg: 210, neckHeight: 1.0, pressure: maxPressure)
                    ),
                ]
            )

        case .whirrClick:
            let iris = 0.45 + 0.50 * min(1.0, 0.4 + maxPressure * 0.6)
            return Utterance(
                name: "Whirr-Click",
                speaker: .walle,
                segments: [
                    Seg(
                        dur: 0.12 * ts,
                        f1: .exp(260, 390),
                        amp2: 0.60,
                        level: .const(0.80 * ls),
                        timbre: .grit(ratio: 1.49, pulseMs: 12),
                        cue: cue(label: "WHIRR", openness: 0.92, irisRadius: iris, ringAngleDeg: 135, neckHeight: 0.90, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.012,
                        f1: .exp(880, 150),
                        level: .const(0.90),
                        timbre: .click,
                        cue: cue(label: "CLICK", openness: 0.95, irisRadius: iris + 0.06, ringAngleDeg: 165, neckHeight: 0.92, pressure: maxPressure)
                    ),
                ]
            )

        case .wooaah:
            return Utterance(
                name: "Woooaah!",
                speaker: .walle,
                segments: [
                    Seg(
                        dur: 0.08,
                        f1: .exp(240, 420),
                        amp2: 0.60,
                        level: .const(0.90),
                        timbre: .grit(ratio: 1.49, pulseMs: 12),
                        cue: cue(label: "WOOOAAH", openness: 1.0, tiltLeft: -18, tiltRight: 18, irisRadius: 0.98, ringAngleDeg: 90, browPlateDeg: -16, neckHeight: 1.0, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.68 * ts,
                        f1: .linear(450, 780),
                        f2: .linear(900, 1180),
                        amp2: 0.65,
                        level: .linear(0.95 * ls, 0.60 * ls),
                        timbre: .buzz(f0: .linear(170 * pf, 115 * pf)),
                        cue: cue(label: "WOOOAAH", openness: 1.0, tiltLeft: -20, tiltRight: 20, irisRadius: 1.0, browPlateDeg: -18, neckHeight: 1.0, pressure: maxPressure)
                    ),
                ]
            )

        case .eh:
            return Utterance(
                name: "Eh?",
                speaker: .walle,
                segments: [
                    Seg(
                        dur: 0.09 * ts,
                        f1: .exp(240, 350),
                        amp2: 0.60,
                        level: .const(0.75 * ls),
                        timbre: .grit(ratio: 1.49, pulseMs: 12),
                        cue: cue(label: "EH?", openness: 0.88, tiltLeft: -15, tiltRight: 10, irisRadius: 0.72, ringAngleDeg: 60, browPlateDeg: -6, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.26 * ts,
                        f1: .const(600),
                        f2: .const(1700),
                        amp2: 0.60,
                        level: .const(0.86 * ls),
                        timbre: .buzz(f0: .custom { u in (u < 0.6 ? 135.0 : 135.0 + 65.0 * (u - 0.6) / 0.4) * pf }),
                        cue: cue(label: "EH?", openness: 0.90, tiltLeft: -15, tiltRight: 10, irisRadius: 0.78, browPlateDeg: -8, pressure: maxPressure)
                    ),
                ]
            )

        case .treads(let tiltNorm):
            let clampedTilt = min(1.0, max(0.0, tiltNorm))
            let pulseMs = max(14.0, 26.0 - clampedTilt * 10.0)
            return Utterance(
                name: "Treads",
                speaker: .walle,
                segments: [
                    Seg(
                        dur: 0.11,
                        f1: .const(140),
                        amp2: 0.70,
                        level: .const(min(1.0, 0.62 + clampedTilt * 0.25 + maxPressure * 0.13)),
                        timbre: .grit(ratio: 1.37, pulseMs: pulseMs, jitter: 0.06),
                        cue: cue(label: "TREADS", openness: 0.82, gazeX: clampedTilt * 0.6, irisRadius: 0.70, ringAngleDeg: 40, neckHeight: 0.82, pressure: maxPressure),
                        feltFriendly: true
                    ),
                    Seg(
                        dur: 0.11,
                        f1: .const(185),
                        amp2: 0.70,
                        level: .const(min(1.0, 0.68 + clampedTilt * 0.22 + maxPressure * 0.10)),
                        timbre: .grit(ratio: 1.37, pulseMs: pulseMs, jitter: 0.06),
                        cue: cue(label: "TREADS", openness: 0.82, gazeX: clampedTilt * 0.6, irisRadius: 0.74, ringAngleDeg: 85, neckHeight: 0.84, pressure: maxPressure),
                        feltFriendly: true
                    ),
                    Seg(
                        dur: 0.015,
                        f1: .const(466),
                        level: .const(0.72),
                        timbre: .click
                    ),
                ]
            )

        case .compactTrash(let pressure):
            let p = min(1.0, max(0.20, max(pressure, maxPressure)))
            let startHz = 300.0 - p * 60.0
            let endHz = max(72.0, 110.0 - p * 30.0)
            let pulseMs = max(14.0, 24.0 - p * 8.0)
            let crunchLevel = min(1.0, 0.62 + p * 0.38)
            var segs: [Seg] = [
                Seg(
                    dur: 0.22,
                    f1: .exp(startHz, startHz * 0.58),
                    amp2: 0.75,
                    level: .const(crunchLevel),
                    timbre: .grit(ratio: 1.37, pulseMs: pulseMs, jitter: 0.08),
                    cue: cue(label: "COMPACTING", openness: 0.45, squint: 0.6 + p * 0.35, irisRadius: 0.50, ringAngleDeg: 140 * p, browPlateDeg: 14 + p * 12, neckHeight: 0.70 - p * 0.15, overlay: .cube, pressure: p),
                    feltFriendly: true
                ),
                Seg(
                    dur: 0.012,
                    f1: .exp(780, 140),
                    level: .const(min(1.0, crunchLevel + 0.1)),
                    timbre: .click,
                    feltFriendly: true
                ),
                Seg(
                    dur: 0.20,
                    f1: .exp(startHz * 0.65, endHz),
                    amp2: 0.80,
                    level: .const(crunchLevel),
                    timbre: .grit(ratio: 1.37, pulseMs: pulseMs, jitter: 0.08),
                    cue: cue(label: "CRUNCH!", openness: 0.30, squint: 0.85, irisRadius: 0.42, ringAngleDeg: 220 * p, browPlateDeg: 22, neckHeight: 0.58, overlay: .cube, pressure: p),
                    feltFriendly: true
                ),
            ]
            if p >= 0.70 {
                segs.append(Seg(
                    dur: 0.025,
                    f1: .exp(400, 90),
                    level: .const(1.0),
                    timbre: .click,
                    cue: cue(label: "CLUNK!", openness: 0.25, squint: 0.90, browPlateDeg: 25, neckHeight: 0.52, overlay: .cube, pressure: 1.0),
                    feltFriendly: true
                ))
            }
            return Utterance(name: "Compact Trash", speaker: .walle, segments: segs, allowFeltUnderFinger: false)

        case .tada:
            return Utterance(
                name: "Ta-da!",
                speaker: .walle,
                segments: [
                    Seg(
                        dur: 0.010,
                        f1: .const(1850),
                        level: .const(0.45),
                        timbre: .noise(1700...1990),
                        cue: cue(label: "TA-DA!", openness: 0.96, smile: 0.75, irisRadius: 0.88, browPlateDeg: -14, neckHeight: 0.98, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.12 * ts,
                        f1: .const(800),
                        f2: .const(1250),
                        amp2: 0.65,
                        level: .const(0.88 * ls),
                        timbre: .buzz(f0: .const(150 * pf)),
                        cue: cue(label: "TA-DA!", openness: 0.96, smile: 0.75, irisRadius: 0.88, browPlateDeg: -14, neckHeight: 0.98, pressure: maxPressure)
                    ),
                    Seg(dur: 0.05, f1: .const(150), level: .const(0), timbre: .silence),
                    Seg(
                        dur: 0.32 * ts,
                        f1: .const(820),
                        f2: .const(1280),
                        amp2: 0.68,
                        level: .const(0.95 * ls),
                        vib: VibratoSpec(rateHz: 6.0, semitones: 0.40),
                        timbre: .buzz(f0: .linear(150 * pf, 185 * pf)),
                        cue: cue(label: "TA-DA!", openness: 1.0, smile: 0.92, irisRadius: 0.96, browPlateDeg: -18, neckHeight: 1.0, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.07,
                        f1: .const(988),
                        level: .linear(0.90, 0.25),
                        timbre: .pure(k: 0.035),
                        cue: cue(label: "TA-DA!", openness: 1.0, smile: 0.95, glow: 0.95, irisRadius: 0.95, neckHeight: 1.0, pressure: maxPressure)
                    ),
                ]
            )

        case .shy:
            return Utterance(
                name: "WALL·E Shy",
                speaker: .walle,
                segments: [
                    Seg(
                        dur: 0.42 * ts,
                        f1: .const(415),
                        f2: .const(988),
                        amp2: 0.48,
                        level: .const(0.68 * ls),
                        timbre: .buzz(f0: .linear(131 * pf, 156 * pf)),
                        cue: cue(label: "SHY", openness: 0.58, tiltLeft: -10, tiltRight: 10, smile: 0.60, irisRadius: 0.58, browPlateDeg: 10, neckHeight: 0.55, overlay: .blush, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.45 * ts,
                        f1: .const(415),
                        f2: .const(988),
                        amp2: 0.52,
                        level: .linear(0.72 * ls, 0.32 * ls),
                        timbre: .buzz(f0: .linear(156 * pf, 175 * pf)),
                        cue: cue(label: "SHY", openness: 0.52, tiltLeft: -12, tiltRight: 12, smile: 0.72, irisRadius: 0.55, browPlateDeg: 12, neckHeight: 0.50, overlay: .blush, pressure: maxPressure)
                    ),
                    Seg(dur: 0.010, f1: .const(932), level: .const(0.55), timbre: .click),
                ]
            )

        case .cubeScare:
            return Utterance(
                name: "Cube Scare!",
                speaker: .walle,
                segments: [
                    Seg(
                        dur: 0.30,
                        f1: .exp(450, 120),
                        amp2: 0.65,
                        level: .const(0.95),
                        timbre: .grit(ratio: 1.49, pulseMs: 14),
                        cue: cue(label: "SCARED!", openness: 0.25, browPlateDeg: 24, neckHeight: 0.20, overlay: .cube, pressure: maxPressure)
                    ),
                    Seg(dur: 0.018, f1: .exp(600, 120), level: .const(0.92), timbre: .click, cue: cue(label: "CUBE", openness: 0.0, neckHeight: 0.0, overlay: .cube)),
                    Seg(dur: 0.055, f1: .const(120), level: .const(0), timbre: .silence),
                    Seg(dur: 0.018, f1: .exp(560, 120), level: .const(0.88), timbre: .click),
                    Seg(dur: 0.055, f1: .const(120), level: .const(0), timbre: .silence),
                    Seg(dur: 0.018, f1: .exp(520, 120), level: .const(0.82), timbre: .click),
                    Seg(dur: 0.85, f1: .const(120), level: .const(0), timbre: .silence, cue: cue(label: "HIDING", openness: 0.0, neckHeight: 0.0, overlay: .cube)),
                    Seg(
                        dur: 0.09,
                        f1: .exp(200, 260),
                        amp2: 0.55,
                        level: .const(0.50),
                        timbre: .grit(ratio: 1.49, pulseMs: 16),
                        cue: cue(label: "PEEK?", openness: 0.45, irisRadius: 0.55, neckHeight: 0.40, overlay: .none)
                    ),
                ]
            )

        case .solarChargeChime:
            // Scale ticks G4(392) -> G5(784), then G-major bloom chord G5(784)+B5(988)+D6(1175), avoiding C#6 dead spot!
            var segs: [Seg] = []
            let ticks: [Double] = [392, 440, 494, 523, 587, 659, 740, 784]
            for (idx, hz) in ticks.enumerated() {
                let prog = Double(idx + 1) / Double(ticks.count)
                segs.append(Seg(
                    dur: 0.022,
                    f1: .const(hz),
                    level: .const(0.52 + 0.35 * prog),
                    timbre: .pure(k: 0.020),
                    cue: cue(label: "CHARGING", openness: 0.72 + 0.25 * prog, smile: 0.4 + 0.4 * prog, glow: 0.6 + 0.35 * prog, neckHeight: 0.85, overlay: .sun, pressure: maxPressure)
                ))
                segs.append(Seg(dur: 0.075, f1: .const(hz), level: .const(0), timbre: .silence))
            }
            // Bloom stage 1: G5
            segs.append(Seg(
                dur: 0.04,
                f1: .const(784),
                level: .const(0.88),
                timbre: .pure(k: 0.040),
                cue: cue(label: "100% SOLAR!", openness: 1.0, smile: 0.95, glow: 1.0, irisRadius: 0.95, neckHeight: 1.0, overlay: .sun, pressure: maxPressure)
            ))
            // Bloom stage 2: G5 + B5
            segs.append(Seg(
                dur: 0.04,
                f1: .const(784),
                f2: .const(988),
                amp2: 0.80,
                level: .const(0.94),
                timbre: .pure(k: 0.040)
            ))
            // Bloom stage 3: G5 + B5 + D6
            segs.append(Seg(
                dur: 0.28,
                f1: .const(784),
                f2: .const(988),
                amp2: 0.80,
                f3: .const(1175),
                amp3: 0.70,
                level: .const(1.0),
                timbre: .pure(k: 0.045),
                cue: cue(label: "100% SOLAR!", openness: 1.0, smile: 1.0, glow: 1.0, irisRadius: 1.0, neckHeight: 1.0, overlay: .sun, pressure: maxPressure)
            ))
            // Sustain G5 + D6 with warm shimmer
            segs.append(Seg(
                dur: 1.10,
                f1: .const(784),
                f2: .const(1175),
                amp2: 0.72,
                level: .linear(0.92, 0.15),
                vib: VibratoSpec(rateHz: 5.0, semitones: 0.08),
                timbre: .pure(k: 0.045),
                cue: cue(label: "CHARGED", openness: 0.95, smile: 0.90, glow: 0.88, neckHeight: 0.96, overlay: .sun, pressure: maxPressure)
            ))
            return Utterance(name: "Solar Chime", speaker: .walle, segments: segs)

        case .lowBattery:
            return Utterance(
                name: "Low Battery",
                speaker: .walle,
                segments: [
                    Seg(
                        dur: 0.85,
                        f1: .linear(500, 420),
                        f2: .linear(850, 740),
                        amp2: 0.55,
                        level: .linear(0.65, 0.18),
                        timbre: .buzz(f0: .linear(140, 90)),
                        cue: cue(label: "LOW BATT", openness: 0.30, tiltLeft: -16, tiltRight: 16, smile: -0.45, glow: 0.30, irisRadius: 0.45, browPlateDeg: 18, neckHeight: 0.35, overlay: .sun)
                    ),
                ]
            )
        }
    }

    static func duetNote(eveHz: Double, walleHz: Double, dur: Double = 0.26, level: Double = 0.85, pressure: Double = 0.5) -> Utterance {
        let safeEve = ResonanceGuard.snapEvePentatonic(eveHz)
        let safeWalle = ResonanceGuard.avoidDeadSpots(walleHz, clampRange: 415.0...600.0)
        return Utterance(
            name: "Hand-Hold Duet",
            speaker: .duo,
            segments: [
                Seg(
                    dur: dur,
                    f1: .const(safeEve),
                    f2: .const(safeWalle),
                    amp2: 0.45 / 0.55, // yields exact (0.55, 0.45) after normalization!
                    level: .const(min(1.0, level)),
                    vib: VibratoSpec(rateHz: 4.5, semitones: 0.18),
                    timbre: .pure(k: 0.042),
                    cue: EyeCue(
                        character: .duo,
                        stateLabel: "HAND HOLD",
                        openness: 0.78,
                        tiltLeftDeg: -8,
                        tiltRightDeg: 8,
                        smile: 0.92,
                        squint: 0.10,
                        size: 1.06,
                        glow: min(1.0, 0.82 + pressure * 0.18),
                        gazeX: 0,
                        gazeY: 0,
                        irisRadius: 0.85,
                        ringAngleDeg: 30,
                        browPlateDeg: -8,
                        neckHeight: 0.88,
                        overlay: .blush,
                        pressurePulse: pressure
                    )
                )
            ]
        )
    }

    static func echoClank(maxPressure: Double) -> Utterance {
        Utterance(
            name: "WALL·E Echo",
            speaker: .walle,
            segments: [
                Seg(
                    dur: 0.022,
                    f1: .const(466),
                    amp2: 0.65,
                    level: .const(min(1.0, 0.80 + maxPressure * 0.20)),
                    timbre: .grit(ratio: 1.37, pulseMs: 16),
                    cue: cue(label: "ECHO", openness: 0.92, smile: 0.50, irisRadius: 0.84, ringAngleDeg: 60, pressure: maxPressure)
                )
            ]
        )
    }
}
