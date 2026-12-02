import Foundation

// MARK: - Trackpad Acoustic Resonance Map (CANON-HD-01 / nospeaker profile)

struct FrequencyRange: Codable, Equatable {
    var minHz: Double
    var maxHz: Double

    func contains(_ hz: Double) -> Bool {
        hz >= minHz && hz <= maxHz
    }

    var midpoint: Double {
        (minHz + maxHz) * 0.5
    }
}

struct ResonanceProfile: Codable, Equatable {
    var peakRange: FrequencyRange
    var goodRanges: [FrequencyRange]
    var deadSpots: [FrequencyRange]
    var updatedAtISO8601: String?

    /// Built-in resonance profile measured on MacBook Force Touch trackpads (nospeaker/README.md):
    /// - Peak: 784–988 Hz
    /// - Good: 660–1050 Hz and 1245–1976 Hz
    /// - Dead spots: 1047–1109 Hz, 1661 Hz (±~2.5%), 2093 Hz (±~2.5%)
    static let builtInDefault = ResonanceProfile(
        peakRange: FrequencyRange(minHz: 784.0, maxHz: 988.0),
        goodRanges: [
            FrequencyRange(minHz: 660.0, maxHz: 1050.0),
            FrequencyRange(minHz: 1245.0, maxHz: 1976.0),
        ],
        deadSpots: [
            FrequencyRange(minHz: 1047.0, maxHz: 1109.0),
            FrequencyRange(minHz: 1620.0, maxHz: 1702.0), // centered on 1661 Hz
            FrequencyRange(minHz: 2040.0, maxHz: 2146.0), // centered on 2093 Hz
        ],
        updatedAtISO8601: nil
    )
}

final class ResonanceMap {
    static let shared = ResonanceMap()

    private var lock = os_unfair_lock()
    private var currentProfile: ResonanceProfile
    private let storageURL: URL

    init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.storageURL = appSupport
                .appendingPathComponent("V8Deck", isDirectory: true)
                .appendingPathComponent("resonance.json")
        }
        self.currentProfile = Self.loadFromDisk(url: self.storageURL) ?? .builtInDefault
    }

    var profile: ResonanceProfile {
        os_unfair_lock_lock(&lock)
        let p = currentProfile
        os_unfair_lock_unlock(&lock)
        return p
    }

    @discardableResult
    func reload() -> ResonanceProfile {
        let loaded = Self.loadFromDisk(url: storageURL) ?? .builtInDefault
        os_unfair_lock_lock(&lock)
        currentProfile = loaded
        os_unfair_lock_unlock(&lock)
        return loaded
    }

    func updateProfile(_ profile: ResonanceProfile, persist: Bool = true) throws {
        var copy = profile
        copy.updatedAtISO8601 = ISO8601DateFormatter().string(from: Date())
        os_unfair_lock_lock(&lock)
        currentProfile = copy
        os_unfair_lock_unlock(&lock)
        if persist {
            try saveToDisk(copy)
        }
    }

    func save() throws {
        let p = profile
        try saveToDisk(p)
    }

    func isDeadSpot(_ hz: Double) -> Bool {
        let p = profile
        return p.deadSpots.contains { $0.contains(hz) }
    }

    func isInPeakBand(_ hz: Double) -> Bool {
        profile.peakRange.contains(hz)
    }

    func isInGoodBand(_ hz: Double) -> Bool {
        profile.goodRanges.contains { $0.contains(hz) }
    }

    /// Gently nudges `hz` away from known glass resonance dead spots (±1 semitone),
    /// preferring the direction that lands outside the dead spot and closer to the peak band.
    func adjustFrequency(_ hz: Double, avoidDeadSpots: Bool) -> Double {
        guard avoidDeadSpots, hz > 0 else { return hz }
        let p = profile
        guard let spot = p.deadSpots.first(where: { $0.contains(hz) }) else {
            return hz
        }

        let semitoneRatio = pow(2.0, 1.0 / 12.0) // ~1.059463
        let down = hz / semitoneRatio
        let up = hz * semitoneRatio

        let downSafe = !p.deadSpots.contains { $0.contains(down) }
        let upSafe = !p.deadSpots.contains { $0.contains(up) }

        if downSafe && !upSafe { return down }
        if upSafe && !downSafe { return up }

        // If hz is at or below the dead spot midpoint, nudge down (e.g. 1047–1078 -> ~988 Hz peak);
        // otherwise nudge up.
        if hz <= spot.midpoint {
            return downSafe ? down : (spot.minHz / semitoneRatio)
        } else {
            return upSafe ? up : (spot.maxHz * semitoneRatio)
        }
    }

    /// Folds `hz` by octaves (powers of 2) into `[minHz, maxHz]` so high-RPM harmonics stay inside
    /// the trackpad acoustic sweet spot (`660–1050 Hz`). If `maxHz < 2 * minHz` causes an octave
    /// step to overshoot, falls back to a musical fifth (`1.5x` / `2/3x`) and clamps safely.
    func sweetSpotFold(_ hz: Double, minHz: Double = 660.0, maxHz: Double = 1050.0) -> Double {
        guard hz > 0, minHz > 0, maxHz >= minHz else { return max(minHz, min(maxHz, hz)) }

        var f = hz
        var guardIter = 0
        while f < minHz && guardIter < 12 {
            f *= 2.0
            guardIter += 1
        }
        guardIter = 0
        while f > maxHz && guardIter < 12 {
            f *= 0.5
            guardIter += 1
        }

        if f < minHz {
            let fifthUp = f * 1.5
            if fifthUp >= minHz && fifthUp <= maxHz {
                f = fifthUp
            } else {
                f = minHz
            }
        } else if f > maxHz {
            let fifthDown = f * (2.0 / 3.0)
            if fifthDown >= minHz && fifthDown <= maxHz {
                f = fifthDown
            } else {
                f = maxHz
            }
        }
        return f
    }

    // MARK: - Persistence

    private static func loadFromDisk(url: URL) -> ResonanceProfile? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ResonanceProfile.self, from: data)
    }

    private func saveToDisk(_ profile: ResonanceProfile) throws {
        let dir = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profile)
        try data.write(to: storageURL, options: .atomic)
    }
}
