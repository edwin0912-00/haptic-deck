import Foundation

// MARK: - EVE Voice & Recipes (G-Major Pentatonic 784–1976 Hz + Transposed Formants 500–2200 Hz)

enum EveState: Equatable {
    case wake
    case scan
    case curious
    case surprised
    case giggle
    case purr
    case callWalle
    case intro
    case directive
    case dormant
    case plasmaCannon
}

enum EveVoice {
    // Clean G-major pentatonic & safe passing tones (avoiding 1047–1109 Hz & 2093 Hz dead spots)
    static let g5: Double = 784.0
    static let a5: Double = 880.0
    static let b5: Double = 988.0
    static let d6: Double = 1175.0
    static let e6: Double = 1319.0
    static let fSharp6: Double = 1480.0
    static let gSharp6: Double = 1661.0
    static let a6: Double = 1760.0
    static let b6: Double = 1976.0

    static func cue(
        label: String,
        openness: Double = 0.88,
        tiltLeft: Double = 0,
        tiltRight: Double = 0,
        smile: Double = 0.15,
        squint: Double = 0,
        size: Double = 1.0,
        glow: Double = 0.72,
        gazeX: Double = 0,
        gazeY: Double = 0,
        overlay: EyeOverlay = .none,
        pressure: Double = 0
    ) -> EyeCue {
        EyeCue(
            character: .eve,
            stateLabel: label,
            openness: openness,
            tiltLeftDeg: tiltLeft,
            tiltRightDeg: tiltRight,
            smile: smile,
            squint: squint,
            size: size,
            glow: min(1.0, glow + pressure * 0.30),
            gazeX: gazeX,
            gazeY: gazeY,
            irisRadius: 0.65,
            ringAngleDeg: 0,
            browPlateDeg: 0,
            neckHeight: 0.9,
            overlay: overlay,
            pressurePulse: pressure
        )
    }

    /// Maps `maxPressure` during purr/touch into purr -> excited giggle -> playful plasma charge.
    static func pressureShiftedState(from base: EveState, maxPressure: Double) -> EveState {
        guard base == .purr else { return base }
        if maxPressure >= 0.75 { return .plasmaCannon }
        if maxPressure >= 0.42 { return .giggle }
        return .purr
    }

    static func utterance(
        for rawState: EveState,
        maxPressure: Double,
        feltOnly: Bool,
        mood: CompanionMood
    ) -> Utterance {
        let state = pressureShiftedState(from: rawState, maxPressure: maxPressure)
        let pf = mood.pitchFactor
        let ts = mood.tempoScale
        let ls = min(1.0, mood.levelScale * (0.88 + maxPressure * 0.18))

        func note(_ hz: Double) -> Double {
            ResonanceGuard.snapEvePentatonic(hz * pf)
        }

        switch state {
        case .wake:
            return Utterance(
                name: "EVE Wake",
                speaker: .eve,
                segments: [
                    Seg(
                        dur: 0.32 * ts,
                        f1: .exp(g5, note(a6)),
                        level: .linear(0.45 * ls, 0.92 * ls),
                        timbre: .pure(k: 0.014),
                        cue: cue(label: "WAKE", openness: 0.35, smile: 0.25, size: 0.95, glow: 0.65, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.07 * ts,
                        f1: .const(note(a6)),
                        level: .const(0.95 * ls),
                        timbre: .pure(k: 0.040),
                        cue: cue(label: "WAKE", openness: 0.95, smile: 0.40, size: 1.08, glow: 0.92, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.14 * ts,
                        f1: .const(note(d6)),
                        level: .linear(0.85 * ls, 0.20 * ls),
                        vib: VibratoSpec(rateHz: 6.0, semitones: 0.15),
                        timbre: .pure(k: 0.045),
                        cue: cue(label: "WAKE", openness: 0.92, smile: 0.30, size: 1.0, glow: 0.78, pressure: maxPressure)
                    ),
                ]
            )

        case .scan:
            let pBoost = 1.0 + maxPressure * 0.22
            return Utterance(
                name: "EVE Scan",
                speaker: .eve,
                segments: [
                    Seg(
                        dur: 0.90 * ts,
                        f1: .triangle(min: g5, max: d6, period: 1.4),
                        f2: .const(b5),
                        amp2: 0.28,
                        level: .const(min(1.0, 0.45 * pBoost * ls)),
                        vib: VibratoSpec(rateHz: 4.0, semitones: 0.0, tremoloDepth: 0.38),
                        timbre: .pure(k: 0.045),
                        cue: cue(label: "SCAN", openness: 0.28, squint: 0.55, size: 0.96, glow: 0.75, overlay: .scanline, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.008,
                        f1: .const(b6),
                        level: .const(min(1.0, 0.65 * pBoost)),
                        timbre: .pure(k: 0.012),
                        cue: cue(label: "SCAN", openness: 0.30, squint: 0.50, glow: 0.88, gazeX: 0.35, overlay: .scanline, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.75 * ts,
                        f1: .triangle(min: d6, max: g5, period: 1.4),
                        level: .const(min(1.0, 0.42 * pBoost * ls)),
                        vib: VibratoSpec(rateHz: 4.0, semitones: 0.0, tremoloDepth: 0.35),
                        timbre: .pure(k: 0.045),
                        cue: cue(label: "SCAN", openness: 0.28, squint: 0.55, glow: 0.72, gazeX: -0.30, overlay: .scanline, pressure: maxPressure)
                    ),
                ]
            )

        case .curious:
            return Utterance(
                name: "Hm?",
                speaker: .eve,
                segments: [
                    Seg(
                        dur: 0.09 * ts,
                        f1: .const(note(a5)),
                        level: .const(0.75 * ls),
                        timbre: .pure(k: 0.038),
                        cue: cue(label: "HM?", openness: 0.86, tiltLeft: -12, tiltRight: 18, smile: 0.10, glow: 0.76, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.16 * ts,
                        f1: .exp(note(a5), note(e6)),
                        level: .linear(0.78 * ls, 0.92 * ls),
                        timbre: .pure(k: 0.032),
                        cue: cue(label: "HM?", openness: 0.95, tiltLeft: -14, tiltRight: 20, smile: 0.20, size: 1.06, glow: 0.86, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.06 * ts,
                        f1: .linear(note(e6), note(fSharp6)),
                        level: .linear(0.88 * ls, 0.35 * ls),
                        timbre: .pure(k: 0.030),
                        cue: cue(label: "HM?", openness: 0.92, tiltLeft: -12, tiltRight: 18, smile: 0.24, glow: 0.80, pressure: maxPressure)
                    ),
                ]
            )

        case .surprised:
            return Utterance(
                name: "EVE !",
                speaker: .eve,
                segments: [
                    Seg(
                        dur: 0.06,
                        f1: .exp(g5, b6),
                        level: .const(1.0),
                        timbre: .pure(k: 0.012),
                        cue: cue(label: "!", openness: 1.0, smile: -0.1, size: 1.30, glow: 1.0, pressure: max(0.6, maxPressure))
                    ),
                    Seg(
                        dur: 0.12,
                        f1: .const(b6),
                        level: .linear(0.95, 0.25),
                        timbre: .pure(k: 0.028),
                        cue: cue(label: "!", openness: 1.0, size: 1.24, glow: 0.95, pressure: max(0.5, maxPressure))
                    ),
                ]
            )

        case .giggle:
            let starts: [Double] = [a6, gSharp6, fSharp6, e6, d6, b5]
            var segs: [Seg] = []
            for (idx, startHz) in starts.enumerated() {
                let endHz = max(g5, ResonanceGuard.snapEvePentatonic(startHz * 0.75))
                let bounceY = (idx % 2 == 0) ? -0.08 : 0.04
                segs.append(Seg(
                    dur: 0.055 * ts,
                    f1: .exp(note(startHz), endHz),
                    level: .const(min(1.0, (0.78 + maxPressure * 0.22) * ls)),
                    vib: VibratoSpec(rateHz: 9.0, semitones: 0.5),
                    timbre: .pure(k: 0.022),
                    cue: cue(label: "HEE-HEE", openness: 0.72, smile: 0.95, size: 1.02 + maxPressure * 0.12, glow: 0.90, gazeY: bounceY, pressure: maxPressure)
                ))
                segs.append(Seg(
                    dur: 0.036 * ts,
                    f1: .const(g5),
                    level: .const(0),
                    timbre: .silence
                ))
            }
            return Utterance(name: "Hee-hee", speaker: .eve, segments: segs)

        case .purr:
            if feltOnly {
                return Utterance(
                    name: "EVE Purr (Felt)",
                    speaker: .eve,
                    segments: [
                        Seg(
                            dur: 0.45,
                            f1: .const(180.0),
                            level: .const(min(0.45, 0.24 + maxPressure * 0.35)),
                            timbre: .pure(k: 0.025),
                            cue: cue(label: "PURR", openness: 0.42, smile: 0.78, glow: 0.70, pressure: maxPressure),
                            feltFriendly: true,
                            gateOnMs: 30.0,
                            gateOffMs: 10.0
                        )
                    ]
                )
            }
            return Utterance(
                name: "EVE Purr",
                speaker: .eve,
                segments: [
                    Seg(
                        dur: 0.78 * ts,
                        f1: .const(g5),
                        f2: .const(d6),
                        amp2: 0.35,
                        level: .linear(0.72 * ls, 0.25 * ls),
                        vib: VibratoSpec(rateHz: 3.0, semitones: 0.3),
                        timbre: .pure(k: 0.045),
                        cue: cue(label: "PURR", openness: 0.48, smile: 0.82, glow: 0.76, pressure: maxPressure),
                        gateOnMs: 30.0,
                        gateOffMs: 10.0
                    )
                ]
            )

        case .callWalle:
            return Utterance(
                name: "Wall-eee!",
                speaker: .eve,
                segments: [
                    Seg(
                        dur: 0.15 * ts,
                        f1: .const(620),
                        f2: .const(950),
                        amp2: 0.65,
                        level: .const(0.84 * ls),
                        timbre: .buzz(f0: .const(290 * pf)),
                        cue: cue(label: "WALL-EEE!", openness: 0.85, smile: 0.55, glow: 0.84, gazeX: -0.45, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.07 * ts,
                        f1: .const(520),
                        f2: .const(1180),
                        amp2: 0.55,
                        level: .const(0.75 * ls),
                        timbre: .buzz(f0: .const(300 * pf)),
                        cue: cue(label: "WALL-EEE!", openness: 0.82, smile: 0.65, glow: 0.86, gazeX: -0.50, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.42 * ts,
                        f1: .const(560),
                        f2: .const(1976),
                        amp2: 0.70,
                        level: .linear(0.92 * ls, 0.40 * ls),
                        vib: VibratoSpec(rateHz: 5.5, semitones: 0.25, onsetSec: 0.16),
                        timbre: .buzz(f0: .custom { t in (t < 0.5 ? (330 + 20 * t * 2) : (350 - 50 * (t - 0.5) * 2)) * pf }),
                        cue: cue(label: "WALL-EEE!", openness: 0.68, smile: 0.88, size: 1.06, glow: 0.94, gazeX: -0.45, pressure: maxPressure)
                    ),
                ]
            )

        case .intro:
            return Utterance(
                name: "Eee-vaa",
                speaker: .eve,
                segments: [
                    Seg(
                        dur: 0.36 * ts,
                        f1: .const(560),
                        f2: .const(1976),
                        amp2: 0.72,
                        level: .const(0.86 * ls),
                        timbre: .buzz(f0: .linear(310 * pf, 335 * pf)),
                        cue: cue(label: "EEE-VAA", openness: 0.55, smile: 0.50, glow: 0.86, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.035,
                        f1: .const(1760),
                        level: .const(0.36 * ls),
                        timbre: .noise(1620...1990),
                        cue: cue(label: "EEE-VAA", openness: 0.20, smile: 0.40, glow: 0.68, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.46 * ts,
                        f1: .const(880),
                        f2: .const(1250),
                        amp2: 0.65,
                        level: .linear(0.92 * ls, 0.30 * ls),
                        vib: VibratoSpec(rateHz: 5.5, semitones: 0.30, onsetSec: 0.20),
                        timbre: .buzz(f0: .linear(300 * pf, 240 * pf)),
                        cue: cue(label: "EEE-VAA", openness: 0.96, smile: 0.60, size: 1.08, glow: 0.92, pressure: maxPressure)
                    ),
                ]
            )

        case .directive:
            var segs: [Seg] = []
            for i in 0..<3 {
                let hi = (i % 2 == 0)
                segs.append(Seg(
                    dur: 0.11 * ts,
                    f1: .const(hi ? e6 : b5),
                    level: .const(0.90),
                    timbre: .pure(k: 0.025),
                    cue: cue(label: "DIRECTIVE?", openness: 0.42, tiltLeft: 10, tiltRight: -10, smile: -0.15, squint: 0.45, glow: 0.90, overlay: .crosshair, pressure: maxPressure)
                ))
            }
            segs.append(Seg(
                dur: 0.28 * ts,
                f1: .linear(740, 880),
                f2: .linear(1319, 1760),
                amp2: 0.62,
                level: .const(0.88),
                timbre: .buzz(f0: .linear(280, 340)),
                cue: cue(label: "DIRECTIVE?", openness: 0.50, tiltLeft: 12, tiltRight: -12, squint: 0.40, glow: 0.95, overlay: .crosshair, pressure: maxPressure)
            ))
            return Utterance(name: "Directive?", speaker: .eve, segments: segs)

        case .dormant:
            return Utterance(
                name: "EVE Dormant",
                speaker: .eve,
                segments: [
                    Seg(
                        dur: 0.65,
                        f1: .exp(d6, g5),
                        level: .linear(0.75, 0.20),
                        timbre: .pure(k: 0.045),
                        cue: cue(label: "DORMANT", openness: 0.18, smile: 0.15, glow: 0.35, overlay: .plantDot, pressure: maxPressure)
                    ),
                    Seg(
                        dur: 0.045,
                        f1: .const(g5),
                        level: .const(0.32),
                        timbre: .pure(k: 0.025),
                        cue: cue(label: "DORMANT", openness: 0.06, glow: 0.24, overlay: .plantDot, pressure: maxPressure)
                    ),
                    Seg(dur: 0.17, f1: .const(g5), level: .const(0), timbre: .silence),
                    Seg(
                        dur: 0.045,
                        f1: .const(g5),
                        level: .const(0.28),
                        timbre: .pure(k: 0.025),
                        cue: cue(label: "DORMANT", openness: 0.05, glow: 0.18, overlay: .plantDot, pressure: maxPressure)
                    ),
                ]
            )

        case .plasmaCannon:
            let pLevel = min(1.0, 0.72 + maxPressure * 0.28)
            return Utterance(
                name: "Plasma Cannon!",
                speaker: .eve,
                segments: [
                    Seg(
                        dur: 0.82 * ts,
                        f1: .exp(g5, b6),
                        level: .linear(0.55, pLevel),
                        vib: VibratoSpec(rateHz: 14.0 + maxPressure * 14.0, semitones: 0.25, tremoloDepth: 0.42),
                        timbre: .pure(k: 0.016),
                        cue: cue(label: "PLASMA CHARGE", openness: 0.55, tiltLeft: 8, tiltRight: -16, squint: 0.55, size: 1.15 + maxPressure * 0.2, glow: 1.0, overlay: .crosshair, pressure: max(0.75, maxPressure))
                    ),
                    Seg(
                        dur: 0.09,
                        f1: .exp(b6, g5),
                        level: .const(1.0),
                        timbre: .pure(k: 0.012),
                        cue: cue(label: "PEW!", openness: 1.0, size: 1.35, glow: 1.0, overlay: .crosshair, pressure: 1.0)
                    ),
                    Seg(
                        dur: 0.036,
                        f1: .const(1865),
                        level: .const(0.70),
                        timbre: .noise(1620...1990)
                    ),
                    Seg(
                        dur: 0.07,
                        f1: .exp(a6, d6),
                        level: .const(0.60),
                        vib: VibratoSpec(rateHz: 9.0, semitones: 0.45),
                        timbre: .pure(k: 0.022),
                        cue: cue(label: "HEE!", openness: 0.65, smile: 0.90, glow: 0.85, pressure: maxPressure * 0.5)
                    ),
                ],
                allowFeltUnderFinger: false
            )
        }
    }

    static func flight(rollDeg: Double, maxPressure: Double) -> Utterance {
        let norm = min(1.0, max(0.0, (abs(rollDeg) - 5.0) / 35.0))
        let targetHz = ResonanceGuard.snapEvePentatonic(g5 + norm * (a6 - g5))
        return Utterance(
            name: "EVE Flight",
            speaker: .eve,
            segments: [
                Seg(
                    dur: 0.14,
                    f1: .const(targetHz),
                    level: .const(min(1.0, 0.40 + norm * 0.45 + maxPressure * 0.15)),
                    timbre: .pure(k: 0.028),
                    cue: cue(label: "FLIGHT", openness: 0.84, smile: 0.45, gazeX: max(-1, min(1, rollDeg / 25.0)), pressure: maxPressure)
                )
            ]
        )
    }

    static func echoPing(step: Int, maxPressure: Double) -> Utterance {
        let hz = (step % 2 == 0) ? b5 : e6
        return Utterance(
            name: "EVE Echo",
            speaker: .eve,
            segments: [
                Seg(
                    dur: 0.07,
                    f1: .const(hz),
                    level: .const(min(1.0, 0.78 + maxPressure * 0.22)),
                    timbre: .pure(k: 0.032),
                    cue: cue(label: "ECHO", openness: 0.95, smile: 0.55, size: 1.08, glow: 0.90, pressure: maxPressure)
                )
            ]
        )
    }
}
