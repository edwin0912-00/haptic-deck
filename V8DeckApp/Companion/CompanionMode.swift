import Foundation
import Combine

// MARK: - Resonance & Dead-Spot Guard (CANON-HD-01)

enum ResonanceGuard {
    static let evePentatonicHz: [Double] = [
        784.0, 880.0, 988.0, 1175.0, 1319.0, 1480.0, 1661.0, 1760.0, 1976.0
    ]

    /// Avoids MacBook trackpad dead spots (1047–1109 Hz C6/C#6, 1568 Hz G6 fair, 2093 Hz C7).
    static func avoidDeadSpots(_ hz: Double, clampRange: ClosedRange<Double> = 65.0...2200.0) -> Double {
        let clamped = min(clampRange.upperBound, max(clampRange.lowerBound, hz))
        if clamped >= 1030.0 && clamped <= 1130.0 {
            return clamped < 1080.0 ? 988.0 : 1175.0
        }
        if clamped >= 1530.0 && clamped <= 1605.0 {
            return clamped < 1568.0 ? 1480.0 : 1661.0
        }
        if clamped >= 2030.0 && clamped <= 2160.0 {
            return 1976.0
        }
        return clamped
    }

    static func snapEvePentatonic(_ hz: Double) -> Double {
        let c = min(1976.0, max(784.0, hz))
        return evePentatonicHz.min(by: { abs($0 - c) < abs($1 - c) }) ?? 988.0
    }

    static func normalizeTones(_ raw: [(hz: Double, amp: Double)]) -> [(hz: Double, amp: Double)] {
        let positive = raw.compactMap { item -> (hz: Double, amp: Double)? in
            guard item.amp > 0.0001, item.hz.isFinite, item.hz > 10.0 else { return nil }
            return (item.hz, item.amp)
        }
        guard !positive.isEmpty else { return [(440.0, 1.0)] }
        let sum = positive.reduce(0.0) { $0 + $1.amp }
        return positive.map { ($0.hz, $0.amp / sum) }
    }
}

// MARK: - Gesture DSL & Utterance Recipes

enum Curve {
    case const(Double)
    case linear(Double, Double)
    case exp(Double, Double)
    case triangle(min: Double, max: Double, period: Double)
    case custom((Double) -> Double)

    func value(at u: Double, elapsed: Double) -> Double {
        let t = min(1.0, max(0.0, u))
        switch self {
        case .const(let v):
            return v
        case .linear(let a, let b):
            return a + (b - a) * t
        case .exp(let a, let b):
            let sa = max(1.0, a)
            let sb = max(1.0, b)
            return sa * pow(sb / sa, t)
        case .triangle(let lo, let hi, let period):
            let p = max(0.05, period)
            let phase = (elapsed / p).truncatingRemainder(dividingBy: 1.0)
            let tri = phase < 0.5 ? (phase * 2.0) : (2.0 - phase * 2.0)
            return lo + (hi - lo) * tri
        case .custom(let fn):
            return fn(t)
        }
    }
}

enum Timbre {
    case pure(k: Double)
    case buzz(f0: Curve)
    case grit(ratio: Double, pulseMs: Double, jitter: Double = 0.06)
    case noise(ClosedRange<Double>)
    case click
    case silence
}

struct VibratoSpec {
    var rateHz: Double
    var semitones: Double
    var onsetSec: Double = 0.0
    var tremoloDepth: Double = 0.0
}

struct Seg {
    var dur: Double
    var f1: Curve
    var f2: Curve? = nil
    var amp2: Double = 0.45
    var f3: Curve? = nil
    var amp3: Double = 0.0
    var level: Curve = .const(0.85)
    var vib: VibratoSpec? = nil
    var timbre: Timbre = .pure(k: 0.035)
    var cue: EyeCue? = nil
    var feltFriendly: Bool = false
    var gateOnMs: Double? = nil
    var gateOffMs: Double? = nil
}

struct Utterance {
    var name: String
    var speaker: CompanionCharacter
    var segments: [Seg]
    var allowFeltUnderFinger: Bool = true
}

enum UtterancePriority: Int, Comparable {
    case banter = 1
    case response = 2
    case forceAction = 3
    case surprise = 4

    static func < (lhs: UtterancePriority, rhs: UtterancePriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct CompanionMood: Equatable {
    var valence: Double = 0.25   // -1 ... +1
    var arousal: Double = 0.15   // -1 ... +1
    var trust: Double = 0.40     // -1 ... +1

    mutating func clamp() {
        valence = min(1.0, max(-1.0, valence))
        arousal = min(1.0, max(-1.0, arousal))
        trust = min(1.0, max(-1.0, trust))
    }

    mutating func decay(dt: Double) {
        let rate = exp(-dt * 0.03)
        valence *= rate
        arousal *= rate
        trust = 0.25 + (trust - 0.25) * exp(-dt * 0.01)
        clamp()
    }

    var pitchFactor: Double {
        let semitones = valence * 1.4 + arousal * 0.8
        return pow(2.0, semitones / 12.0)
    }

    var tempoScale: Double {
        min(1.25, max(0.80, 1.0 - arousal * 0.15))
    }

    var levelScale: Double {
        min(1.0, max(0.65, 0.85 + arousal * 0.15))
    }
}

// MARK: - Utterance Player (Phase-Integer Synthesis + Felt Mode)

final class UtterancePlayer {
    private struct QueuedItem {
        let utterance: Utterance
        let priority: UtterancePriority
        let forceFeltOverride: Bool
        let deferredHeard: Utterance?
    }

    private var lock = os_unfair_lock()
    private var lease: MotorLeaseHandling?
    private var thread: Thread?
    private var stopFlag = false
    private var cancelCurrentFlag = false
    private var queue: [QueuedItem] = []
    private var pendingLiftUtterance: Utterance?

    private var isTouchingGlass = false
    private var muted = false
    private var clamshellClosed = false
    private var micActive = false
    private var thermalState: ProcessInfo.ThermalState = .nominal

    private let onCue: (EyeCue, String) -> Void

    init(onCue: @escaping (EyeCue, String) -> Void) {
        self.onCue = onCue
    }

    func start(lease: MotorLeaseHandling) {
        stop()
        os_unfair_lock_lock(&lock)
        self.lease = lease
        self.stopFlag = false
        self.cancelCurrentFlag = false
        self.queue.removeAll()
        os_unfair_lock_unlock(&lock)

        let worker = Thread { [weak self] in
            self?.runLoop()
        }
        worker.name = "com.v8deck.companion.player"
        worker.qualityOfService = .userInteractive
        os_unfair_lock_lock(&lock)
        self.thread = worker
        os_unfair_lock_unlock(&lock)
        worker.start()
    }

    func stop() {
        os_unfair_lock_lock(&lock)
        stopFlag = true
        cancelCurrentFlag = true
        queue.removeAll()
        pendingLiftUtterance = nil
        let existing = thread
        thread = nil
        lease = nil
        os_unfair_lock_unlock(&lock)

        existing?.cancel()
        if let existing, !existing.isMainThread, Thread.current != existing {
            let deadline = Date().addingTimeInterval(0.09)
            while !existing.isFinished && Date() < deadline {
                usleep(2000)
            }
        }
    }

    func updateEnvironment(
        touching: Bool,
        clamshellClosed: Bool,
        micActive: Bool,
        thermalState: ProcessInfo.ThermalState,
        muted: Bool
    ) {
        var releaseToEnqueue: Utterance?
        os_unfair_lock_lock(&lock)
        let wasTouching = self.isTouchingGlass
        self.isTouchingGlass = touching
        self.clamshellClosed = clamshellClosed
        self.micActive = micActive
        self.thermalState = thermalState
        self.muted = muted
        if wasTouching && !touching, let pending = pendingLiftUtterance {
            pendingLiftUtterance = nil
            releaseToEnqueue = pending
        }
        os_unfair_lock_unlock(&lock)

        if let releaseToEnqueue {
            enqueue(releaseToEnqueue, priority: .response, bargeIn: false, forceFeltOverride: false, deferredOnLift: nil)
        }
    }

    func enqueue(
        _ utterance: Utterance,
        priority: UtterancePriority,
        bargeIn: Bool = false,
        forceFeltOverride: Bool = false,
        deferredOnLift: Utterance? = nil
    ) {
        os_unfair_lock_lock(&lock)
        if bargeIn || priority == .surprise {
            queue.removeAll { $0.priority <= priority }
            cancelCurrentFlag = true
        }
        if let deferredOnLift, isTouchingGlass {
            pendingLiftUtterance = deferredOnLift
        }
        queue.append(QueuedItem(
            utterance: utterance,
            priority: priority,
            forceFeltOverride: forceFeltOverride,
            deferredHeard: deferredOnLift
        ))
        queue.sort { $0.priority > $1.priority }
        if queue.count > 6 {
            queue = Array(queue.prefix(6))
        }
        os_unfair_lock_unlock(&lock)
    }

    private func isStopped() -> Bool {
        os_unfair_lock_lock(&lock)
        let s = stopFlag || (lease?.isRevoked ?? true)
        os_unfair_lock_unlock(&lock)
        return s || Thread.current.isCancelled
    }

    private func popNext() -> QueuedItem? {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard !stopFlag, !queue.isEmpty else { return nil }
        cancelCurrentFlag = false
        return queue.removeFirst()
    }

    private func runLoop() {
        while !isStopped() {
            if let item = popNext() {
                playUtterance(item)
                sleepCheckingCancel(0.16) // Natural dialogue pause (150–400 ms)
            } else {
                usleep(6000)
            }
        }
    }

    private func shouldAbortCurrent() -> Bool {
        os_unfair_lock_lock(&lock)
        let abort = stopFlag || cancelCurrentFlag || (lease?.isRevoked ?? true)
        os_unfair_lock_unlock(&lock)
        return abort || Thread.current.isCancelled
    }

    private func sleepCheckingCancel(_ seconds: Double) {
        let end = mach_absolute_time() + secondsToMachTicks(seconds)
        while mach_absolute_time() < end && !shouldAbortCurrent() {
            usleep(3000)
        }
    }

    private func playUtterance(_ item: QueuedItem) {
        let utt = item.utterance
        for seg in utt.segments {
            if shouldAbortCurrent() { return }
            if let cue = seg.cue {
                onCue(cue, utt.name)
            }
            synthesize(seg: seg, allowFeltMode: utt.allowFeltUnderFinger && !item.forceFeltOverride)
        }
    }

    private func synthesize(seg: Seg, allowFeltMode: Bool) {
        os_unfair_lock_lock(&lock)
        let currentLease = lease
        let touching = isTouchingGlass
        let silentHardware = muted || clamshellClosed || micActive || thermalState == .critical
        let thermalScale: Double = (thermalState == .serious) ? 0.65 : 1.0
        os_unfair_lock_unlock(&lock)

        let startTicks = mach_absolute_time()
        var elapsed = 0.0
        let total = max(0.004, seg.dur)

        if case .silence = seg.timbre {
            sleepCheckingCancel(total)
            return
        }

        while elapsed < total && !shouldAbortCurrent() {
            let u = min(1.0, elapsed / total)
            let rawF1 = seg.f1.value(at: u, elapsed: elapsed)
            let rawF2 = seg.f2?.value(at: u, elapsed: elapsed)
            let rawF3 = seg.f3?.value(at: u, elapsed: elapsed)
            var rawLevel = seg.level.value(at: u, elapsed: elapsed) * thermalScale

            var vibMult = 1.0
            if let vib = seg.vib, elapsed >= vib.onsetSec {
                let phase = 2.0 * Double.pi * vib.rateHz * (elapsed - vib.onsetSec)
                if vib.semitones > 0 {
                    vibMult = pow(2.0, (sin(phase) * vib.semitones) / 12.0)
                }
                if vib.tremoloDepth > 0 {
                    rawLevel *= 1.0 - vib.tremoloDepth * (0.5 - 0.5 * cos(phase))
                }
            }

            if let onMs = seg.gateOnMs, let offMs = seg.gateOffMs {
                let cycle = (onMs + offMs) / 1000.0
                if cycle > 0.004 {
                    let pos = elapsed.truncatingRemainder(dividingBy: cycle)
                    if pos > onMs / 1000.0 {
                        let gap = min(offMs / 1000.0, total - elapsed)
                        elapsed += max(0.004, gap)
                        waitUntil(startTicks + secondsToMachTicks(elapsed))
                        continue
                    }
                }
            }

            let f1 = ResonanceGuard.avoidDeadSpots(rawF1 * vibMult)
            let f2 = rawF2.map { ResonanceGuard.avoidDeadSpots($0 * vibMult) }
            let f3 = rawF3.map { ResonanceGuard.avoidDeadSpots($0 * vibMult) }

            var stepDur = 0.016
            var tones: [(hz: Double, amp: Double)] = []

            switch seg.timbre {
            case .pure(let k):
                stepDur = max(0.004, max(1.0, (k * f1).rounded()) / max(40.0, f1))
                tones.append((f1, 1.0))
                if let f2 { tones.append((f2, max(0.05, seg.amp2))) }
                if let f3, seg.amp3 > 0 { tones.append((f3, seg.amp3)) }

            case .buzz(let f0Curve):
                let f0 = max(65.0, min(420.0, f0Curve.value(at: u, elapsed: elapsed)))
                stepDur = max(0.004, min(0.025, 1.0 / f0))
                tones.append((f1, 1.0))
                if let f2 { tones.append((f2, max(0.1, seg.amp2))) }
                if let f3, seg.amp3 > 0 { tones.append((f3, seg.amp3)) }

            case .grit(let ratio, let pulseMs, let jitter):
                let jit = 1.0 + Double.random(in: -jitter...jitter)
                let base = max(55.0, f1 * jit)
                stepDur = max(0.006, pulseMs / 1000.0)
                tones.append((base, 1.0))
                tones.append((min(2200.0, base * ratio), max(0.25, seg.amp2)))

            case .noise(let range):
                stepDur = 0.004
                let a = ResonanceGuard.avoidDeadSpots(Double.random(in: range))
                let b = ResonanceGuard.avoidDeadSpots(Double.random(in: range))
                let c = ResonanceGuard.avoidDeadSpots(Double.random(in: range))
                tones = [(a, 0.34), (b, 0.33), (c, 0.33)]

            case .click:
                stepDur = max(0.004, min(0.025, total))
                tones.append((f1, 1.0))
                if let f2 { tones.append((f2, max(0.1, seg.amp2))) }

            case .silence:
                stepDur = total
            }

            // Finger-on-glass felt safety invariant (CANON-HD-01 / §5.5 #7):
            // While a finger is touching gently on the glass, cap output to <= 0.5 and <= 250 Hz.
            if touching && allowFeltMode {
                let feltFreq = seg.feltFriendly ? min(250.0, max(25.0, f1)) : min(250.0, max(65.0, f1 * 0.22))
                tones = [(feltFreq, 1.0)]
                rawLevel = min(0.5, rawLevel)
                stepDur = max(0.012, min(0.040, stepDur))
            }

            let clampedLevel = Float(min(1.0, max(0.0, rawLevel)))
            let normalized = ResonanceGuard.normalizeTones(tones)
            let playMs = max(4.0, min(stepDur, max(0.004, total - elapsed)) * 1000.0)

            if !silentHardware, let currentLease, !currentLease.isRevoked, clampedLevel > 0.001 {
                currentLease.play(normalized, ms: playMs, level: clampedLevel)
            }

            elapsed += stepDur
            waitUntil(startTicks + secondsToMachTicks(elapsed))
        }
    }

    private func waitUntil(_ targetTicks: UInt64) {
        let margin = secondsToMachTicks(0.0015)
        while !shouldAbortCurrent() {
            let now = mach_absolute_time()
            if now >= targetTicks { return }
            if targetTicks - now > margin {
                let remainingNs = machTicksToSeconds(targetTicks - now - margin)
                usleep(useconds_t(max(100.0, remainingNs * 1e6)))
            }
        }
    }
}

private let machTimebaseInfo: mach_timebase_info_data_t = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return info
}()

@inline(__always)
func secondsToMachTicks(_ seconds: Double) -> UInt64 {
    guard seconds > 0 else { return 0 }
    let ns = seconds * 1e9
    return UInt64(ns * Double(machTimebaseInfo.denom) / Double(machTimebaseInfo.numer))
}

@inline(__always)
func machTicksToSeconds(_ ticks: UInt64) -> Double {
    Double(ticks) * Double(machTimebaseInfo.numer) / Double(machTimebaseInfo.denom) / 1e9
}

// MARK: - CompanionMode Coordinator

final class CompanionMode: ObservableObject {
    @Published var character: CompanionCharacter = .duo
    @Published var eyeCue: EyeCue = EyeCue()
    @Published var lastUtteranceName: String = "IDLE"
    @Published var maxPressure: Double = 0.0
    @Published var eveMood: CompanionMood = CompanionMood()
    @Published var walleMood: CompanionMood = CompanionMood()
    @Published var muted: Bool = false {
        didSet { syncEnvironment() }
    }

    private var lease: MotorLeaseHandling?
    private let director = DialogueDirector()
    private lazy var player = UtterancePlayer { [weak self] cue, name in
        DispatchQueue.main.async {
            guard let self else { return }
            var patched = cue
            patched.character = self.character
            self.eyeCue = patched
            self.lastUtteranceName = name
        }
    }

    private var brainTimer: DispatchSourceTimer?
    private var lastFrameTimestamp: Double = 0
    private var lastTouches: [TouchContact] = []
    private var appKitPressure: Double = 0.0
    private var activeTouchDown: Bool = false
    private var lidClosed: Bool = false
    private var micActive: Bool = false
    private var thermalState: ProcessInfo.ThermalState = .nominal
    private var lastInteractionTime: TimeInterval = Date().timeIntervalSinceReferenceDate
    private var lastTickTime: TimeInterval = Date().timeIntervalSinceReferenceDate
    private var wasForcePressing: Bool = false
    private var activeForceCharacter: CompanionCharacter = .walle

    init() {
        director.delegate = self
    }

    func activate(lease: MotorLeaseHandling) {
        self.lease = lease
        player.start(lease: lease)
        startBrainTimer()
        let wakeUtt = director.utteranceForOpen(character: character)
        player.enqueue(wakeUtt, priority: .response, bargeIn: true)
    }

    func deactivate() {
        brainTimer?.cancel()
        brainTimer = nil
        player.stop()
        lease = nil
    }

    func setCharacter(_ newCharacter: CompanionCharacter) {
        character = newCharacter
        var cue = eyeCue
        cue.character = newCharacter
        eyeCue = cue
        director.resetIdleTimer()
        let greeting: Utterance
        switch newCharacter {
        case .eve:
            greeting = EveVoice.utterance(for: .intro, maxPressure: maxPressure, feltOnly: false, mood: eveMood)
        case .walle:
            greeting = WalleVoice.utterance(for: .whirrClick, maxPressure: maxPressure, feltOnly: false, mood: walleMood)
        case .duo:
            greeting = EveVoice.utterance(for: .callWalle, maxPressure: maxPressure, feltOnly: false, mood: eveMood)
        }
        player.enqueue(greeting, priority: .response, bargeIn: true)
    }

    func updateAppKitPressure(_ pressure: Double, normalizedPoint: CGPoint? = nil, touching: Bool) {
        let clampedP = min(1.0, max(0.0, pressure))
        appKitPressure = clampedP
        let effectivePressure = max(clampedP, maxPressureFromTouches(lastTouches))
        maxPressure = effectivePressure
        activeTouchDown = touching || lastTouches.contains(where: { $0.down })

        if let pt = normalizedPoint, touching {
            let x = Float(min(1.0, max(0.0, pt.x)))
            let y = Float(min(1.0, max(0.0, pt.y)))
            updateGaze(x: Double(x * 2.0 - 1.0), y: Double((1.0 - y) * 2.0 - 1.0), pressure: effectivePressure)
            handlePressureProgression(x: x, pressure: effectivePressure)
        } else if !touching && wasForcePressing {
            finishForcePress()
        }
        syncEnvironment()
    }

    func ingest(frame: SensorFrame) {
        lastFrameTimestamp = frame.timestamp
        lastTouches = frame.touches
        lidClosed = (frame.lidDeg ?? 90.0) < 5.0
        micActive = frame.micActive
        thermalState = frame.thermalState

        let framePressure = max(frame.maxPressure, max(appKitPressure, maxPressureFromTouches(frame.touches)))
        maxPressure = min(1.0, max(0.0, framePressure))
        let touching = frame.touches.contains(where: { $0.down })
        activeTouchDown = touching || appKitPressure > 0.02

        if let primary = frame.touches.first(where: { $0.down }) {
            lastInteractionTime = Date().timeIntervalSinceReferenceDate
            updateGaze(x: Double(primary.x * 2.0 - 1.0), y: Double(primary.y * 2.0 - 1.0), pressure: maxPressure)
            handlePressureProgression(x: primary.x, pressure: maxPressure)
        } else if wasForcePressing {
            finishForcePress()
        }

        syncEnvironment()
    }

    func handle(event: SensorEvent) {
        lastInteractionTime = Date().timeIntervalSinceReferenceDate
        let plan = director.handle(
            event: event,
            character: character,
            maxPressure: maxPressure,
            touchingGlass: activeTouchDown
        )
        applyMoodDeltas(plan.eveDelta, plan.walleDelta)
        for item in plan.utterances {
            player.enqueue(
                item.utterance,
                priority: item.priority,
                bargeIn: item.bargeIn,
                forceFeltOverride: item.forceFeltOverride,
                deferredOnLift: item.deferredOnLift
            )
        }
    }

    func triggerShowcase(_ stateName: String) {
        lastInteractionTime = Date().timeIntervalSinceReferenceDate
        let p = max(0.25, maxPressure)
        let utt: Utterance
        switch stateName {
        case "eve.wake": utt = EveVoice.utterance(for: .wake, maxPressure: p, feltOnly: false, mood: eveMood)
        case "eve.scan": utt = EveVoice.utterance(for: .scan, maxPressure: p, feltOnly: false, mood: eveMood)
        case "eve.curious": utt = EveVoice.utterance(for: .curious, maxPressure: p, feltOnly: false, mood: eveMood)
        case "eve.giggle": utt = EveVoice.utterance(for: .giggle, maxPressure: p, feltOnly: false, mood: eveMood)
        case "eve.purr": utt = EveVoice.utterance(for: .purr, maxPressure: p, feltOnly: activeTouchDown, mood: eveMood)
        case "eve.cannon": utt = EveVoice.utterance(for: .plasmaCannon, maxPressure: max(0.85, p), feltOnly: false, mood: eveMood)
        case "walle.wake": utt = WalleVoice.utterance(for: .morningWake, maxPressure: p, feltOnly: false, mood: walleMood)
        case "walle.compact": utt = WalleVoice.utterance(for: .compactTrash(pressure: max(0.75, p)), maxPressure: max(0.75, p), feltOnly: false, mood: walleMood)
        case "walle.tada": utt = WalleVoice.utterance(for: .tada, maxPressure: p, feltOnly: false, mood: walleMood)
        case "walle.chime": utt = WalleVoice.utterance(for: .solarChargeChime, maxPressure: p, feltOnly: false, mood: walleMood)
        case "duo.handHold":
            handle(event: .handHold(pressure: max(0.5, p)))
            return
        default:
            utt = EveVoice.utterance(for: .intro, maxPressure: p, feltOnly: false, mood: eveMood)
        }
        player.enqueue(utt, priority: .response, bargeIn: true)
    }

    private func handlePressureProgression(x: Float, pressure: Double) {
        guard pressure >= 0.45 else { return }
        if !wasForcePressing {
            wasForcePressing = true
            switch character {
            case .eve: activeForceCharacter = .eve
            case .walle: activeForceCharacter = .walle
            case .duo: activeForceCharacter = (x < 0.5) ? .walle : .eve
            }
            handle(event: .forcePress(x: x, pressure: pressure))
        }
    }

    private func finishForcePress() {
        wasForcePressing = false
        if activeForceCharacter == .walle || character == .walle {
            let tada = WalleVoice.utterance(for: .tada, maxPressure: maxPressure, feltOnly: false, mood: walleMood)
            player.enqueue(tada, priority: .response, bargeIn: false)
        } else {
            let happy = EveVoice.utterance(for: .giggle, maxPressure: maxPressure, feltOnly: false, mood: eveMood)
            player.enqueue(happy, priority: .response, bargeIn: false)
        }
    }

    private func updateGaze(x: Double, y: Double, pressure: Double) {
        var cue = eyeCue
        cue.gazeX = min(1.0, max(-1.0, x))
        cue.gazeY = min(1.0, max(-1.0, y))
        cue.pressurePulse = pressure
        cue.glow = min(1.0, max(0.45, 0.55 + pressure * 0.45))
        eyeCue = cue
    }

    private func maxPressureFromTouches(_ touches: [TouchContact]) -> Double {
        touches.reduce(0.0) { acc, c in
            guard c.down else { return acc }
            let sizePressure = min(1.0, max(0.0, (Double(c.size) - 0.8) / 2.4))
            return max(acc, max(Double(c.pressure), sizePressure))
        }
    }

    private func syncEnvironment() {
        player.updateEnvironment(
            touching: activeTouchDown,
            clamshellClosed: lidClosed,
            micActive: micActive,
            thermalState: thermalState,
            muted: muted
        )
    }

    private func applyMoodDeltas(_ eveDelta: CompanionMood?, _ walleDelta: CompanionMood?) {
        if let d = eveDelta {
            eveMood.valence += d.valence
            eveMood.arousal += d.arousal
            eveMood.trust += d.trust
            eveMood.clamp()
        }
        if let d = walleDelta {
            walleMood.valence += d.valence
            walleMood.arousal += d.arousal
            walleMood.trust += d.trust
            walleMood.clamp()
        }
    }

    private func startBrainTimer() {
        brainTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in
            self?.brainTick()
        }
        timer.resume()
        brainTimer = timer
    }

    private func brainTick() {
        let now = Date().timeIntervalSinceReferenceDate
        let dt = min(1.0, max(0.01, now - lastTickTime))
        lastTickTime = now
        let idleSec = now - lastInteractionTime

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.eveMood.decay(dt: dt)
            self.walleMood.decay(dt: dt)
            if let banter = self.director.idleTick(
                idleSeconds: idleSec,
                character: self.character,
                eveMood: self.eveMood,
                walleMood: self.walleMood
            ) {
                self.lastInteractionTime = now
                for item in banter {
                    self.player.enqueue(item.utterance, priority: item.priority, bargeIn: false)
                }
            }
        }
    }
}

extension CompanionMode: DialogueDirectorDelegate {
    func directorCurrentMoods() -> (eve: CompanionMood, walle: CompanionMood) {
        (eveMood, walleMood)
    }
}
