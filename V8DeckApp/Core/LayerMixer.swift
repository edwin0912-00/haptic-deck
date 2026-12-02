import Foundation

// MARK: - 7-Band Non-Boosting Layer Mixer (CANON-HD-01)

struct BandToneInput {
    let band: MixerBand
    let hz: Double
    let weight: Double
}

struct MixedActuationFrame: Equatable {
    let tones: [(hz: Double, amp: Double)]
    let level: Float
    let totalActiveWeight: Double

    var shouldSkip: Bool {
        tones.isEmpty || level <= 0.0001 || totalActiveWeight <= 0
    }

    static func == (lhs: MixedActuationFrame, rhs: MixedActuationFrame) -> Bool {
        guard lhs.level == rhs.level,
              lhs.totalActiveWeight == rhs.totalActiveWeight,
              lhs.tones.count == rhs.tones.count else { return false }
        for (a, b) in zip(lhs.tones, rhs.tones) {
            if abs(a.hz - b.hz) > 1e-6 || abs(a.amp - b.amp) > 1e-6 { return false }
        }
        return true
    }
}

final class LayerMixer {
    private let resonanceMap: ResonanceMap

    init(resonanceMap: ResonanceMap = .shared) {
        self.resonanceMap = resonanceMap
    }

    /// Mixes candidate band tones using CANON-HD-01 non-boosting budget math:
    /// - Each band's active weight is `a_i = max(0, rawWeight) * effectiveGain(band) * bandPassGain(hz)`.
    /// - `S = sum(a_i)`. If `S == 0`, returns empty tones / `level = 0` so actuation is skipped.
    /// - Otherwise normalizes relative tone amplitudes `a_i / S` (sum == 1.0) and sets
    ///   `level = Float(master * quietScale * envelope * min(S, 1.0))` clamped to `0...1`.
    func mix(
        inputs: [BandToneInput],
        settings: MixerSettings,
        quietScale: Double = 1.0,
        envelope: Double = 1.0
    ) -> MixedActuationFrame {
        var active: [(hz: Double, a: Double)] = []
        active.reserveCapacity(inputs.count)

        for item in inputs {
            guard item.hz > 1.0, item.weight > 0.0 else { continue }
            let bandGain = settings.effectiveGain(for: item.band)
            guard bandGain > 0.0 else { continue }

            let adjustedHz = resonanceMap.adjustFrequency(item.hz, avoidDeadSpots: settings.avoidDeadSpots)
            let bpAtten = bandPassGain(
                hz: adjustedHz,
                minHz: settings.bandPassMinHz,
                maxHz: settings.bandPassMaxHz
            )
            let a = item.weight * bandGain * bpAtten
            if a > 1e-6 {
                active.append((hz: adjustedHz, a: a))
            }
        }

        let totalS = active.reduce(0.0) { $0 + $1.a }
        guard totalS > 1e-6 else {
            return MixedActuationFrame(tones: [], level: 0.0, totalActiveWeight: 0.0)
        }

        let normalizedTones = active.map { (hz: $0.hz, amp: $0.a / totalS) }
        let rawLevel = max(0.0, settings.master) * max(0.0, quietScale) * max(0.0, envelope) * min(totalS, 1.0)
        let clampedLevel = Float(min(1.0, max(0.0, rawLevel)))

        return MixedActuationFrame(
            tones: normalizedTones,
            level: clampedLevel,
            totalActiveWeight: totalS
        )
    }

    /// Smooth C1 raised-cosine band-pass rolloff at `minHz...maxHz`.
    /// Returns `1.0` inside `[minHz, maxHz]`, tapering smoothly to `0.0` outside the skirt.
    func bandPassGain(hz: Double, minHz: Double, maxHz: Double) -> Double {
        let lo = max(10.0, minHz)
        let hi = max(lo + 10.0, maxHz)
        let lowSkirt = lo * 0.60
        let highSkirt = hi * 1.35

        if hz <= lowSkirt || hz >= highSkirt {
            return 0.0
        }
        if hz < lo {
            let t = (hz - lowSkirt) / max(1.0, lo - lowSkirt)
            return 0.5 * (1.0 - cos(.pi * t))
        }
        if hz > hi {
            let t = (highSkirt - hz) / max(1.0, highSkirt - hi)
            return 0.5 * (1.0 - cos(.pi * t))
        }
        return 1.0
    }
}
