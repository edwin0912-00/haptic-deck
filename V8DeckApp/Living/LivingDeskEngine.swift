import AppKit
import Combine
import Foundation

// MARK: - Canonical Living Mode & Knock Rhythm Duel (CANON-HD-01 §5.1)

enum ClickTexture: String, CaseIterable, Identifiable {
    case mech = "Mech"
    case typewriter = "Друкар"
    case bubble = "Крапля"

    var id: String { rawValue }
}

enum KnockDuelPhase: Equatable {
    case listening
    case echoing
    case awaitingChallenge(targetDelays: [Double], level: Int)
    case celebrating

    var label: String {
        switch self {
        case .listening: return "Слухаю стук"
        case .echoing: return "Відстукую…"
        case .awaitingChallenge(let delays, _):
            return "Твій хід: \(delays.count + 1) уд."
        case .celebrating: return "Влучно!"
        }
    }
}

enum KnockDuelAction: Equatable {
    case playEcho(delays: [Double], challengeAfter: [Double]?, level: Int)
    case playWin(streak: Int, nextChallenge: [Double]?, level: Int)
    case playMissNudge
}

/// Deterministic, zero-I/O state machine for human↔Mac knock call-and-response rhythm play.
final class KnockDuelStateMachine {
    static let challengeBank: [[Double]] = [
        [0.19, 0.19],               // раз-два-три
        [0.15, 0.34],               // тук-тук ... тук
        [0.16, 0.16, 0.16],         // 1-2-3-4
        [0.14, 0.28, 0.14],         // шафл 1-2-3-4
        [0.18, 0.14, 0.28, 0.14]    // 5-beat syncopation
    ]

    private(set) var phase: KnockDuelPhase = .listening
    private(set) var streak: Int = 0
    private(set) var roundCount: Int = 0
    private(set) var lockoutUntil: Double = 0.0
    private(set) var pendingFlushAt: Double? = nil

    private var phraseStartTime: Double? = nil
    private var phraseDelays: [Double] = []
    private var lastBeatTime: Double = 0.0
    private var echoExchangesSinceChallenge: Int = 0
    private let phraseMergeWindow: Double = 0.58
    private let postEchoTailSec: Double = 0.20

    func reset() {
        phase = .listening
        streak = 0
        roundCount = 0
        lockoutUntil = 0.0
        pendingFlushAt = nil
        phraseStartTime = nil
        phraseDelays.removeAll()
        lastBeatTime = 0.0
        echoExchangesSinceChallenge = 0
    }

    /// Extends anti-self-excitation lockout whenever the motor plays knocks (`playbackSec` total duration).
    func armEchoLockout(at timestamp: Double, playbackSec: Double) {
        lockoutUntil = max(lockoutUntil, timestamp + max(0.0, playbackSec) + postEchoTailSec)
    }

    /// Starts an explicit Mac->User rhythm challenge immediately (e.g. button press "Виклик").
    func startDirectChallenge(at timestamp: Double) -> [Double] {
        let level = min(Self.challengeBank.count - 1, roundCount)
        let target = Self.challengeBank[level]
        phase = .awaitingChallenge(targetDelays: target, level: level + 1)
        phraseStartTime = nil
        phraseDelays.removeAll()
        pendingFlushAt = nil
        let dur = target.reduce(0.0, +)
        armEchoLockout(at: timestamp, playbackSec: dur + 0.08)
        return target
    }

    /// Records a recognized `.knockPattern` at `timestamp`. Returns an immediate action if complete,
    /// or arms `pendingFlushAt` when waiting briefly for a slower follow-up knock.
    @discardableResult
    func ingestKnockPattern(delays: [Double], at timestamp: Double) -> KnockDuelAction? {
        guard timestamp >= lockoutUntil else { return nil }

        appendPhrase(delays: delays, at: timestamp)
        let totalBeats = phraseDelays.count + 1

        if case .awaitingChallenge(let targetDelays, _) = phase {
            let expectedBeats = targetDelays.count + 1
            if totalBeats >= expectedBeats {
                return resolveCurrentPhrase(at: timestamp)
            }
            pendingFlushAt = timestamp + 0.36
            return nil
        }

        // Fast multi-knock pattern (`2+` knocks already clustered): mirror immediately.
        if !delays.isEmpty || totalBeats >= 2 {
            return resolveCurrentPhrase(at: timestamp)
        }

        // Single knock: pause slightly to merge relaxed human "раз ... два" beats.
        pendingFlushAt = timestamp + 0.28
        return nil
    }

    /// Flushes a queued single/partial beat phrase once silence exceeds `pendingFlushAt`.
    @discardableResult
    func tick(at timestamp: Double) -> KnockDuelAction? {
        if case .celebrating = phase, timestamp >= lockoutUntil {
            phase = .listening
        }
        guard let flushAt = pendingFlushAt, timestamp >= flushAt else { return nil }
        return resolveCurrentPhrase(at: timestamp)
    }

    static func matchesPattern(userDelays: [Double], targetDelays: [Double]) -> Bool {
        guard userDelays.count == targetDelays.count else { return false }
        for (u, t) in zip(userDelays, targetDelays) {
            if abs(u - t) > 0.26 {
                return false
            }
        }
        return true
    }

    // MARK: - Helpers

    private func appendPhrase(delays: [Double], at timestamp: Double) {
        let clamped = delays.map { min(0.75, max(0.06, $0)) }
        if phraseStartTime != nil, (timestamp - lastBeatTime) <= phraseMergeWindow {
            let gap = min(0.65, max(0.06, timestamp - lastBeatTime))
            phraseDelays.append(gap)
            phraseDelays.append(contentsOf: clamped)
        } else {
            phraseStartTime = timestamp
            phraseDelays = clamped
        }
        var end = timestamp
        for d in clamped { end += d }
        lastBeatTime = end
    }

    private func resolveCurrentPhrase(at timestamp: Double) -> KnockDuelAction? {
        guard phraseStartTime != nil else { return nil }
        let captured = phraseDelays
        phraseStartTime = nil
        phraseDelays.removeAll()
        pendingFlushAt = nil

        if case .awaitingChallenge(let targetDelays, _) = phase {
            if Self.matchesPattern(userDelays: captured, targetDelays: targetDelays) {
                streak += 1
                roundCount += 1
                let nextIdx = min(Self.challengeBank.count - 1, roundCount)
                let nextChallenge = Self.challengeBank[nextIdx]
                let pausePlusPlayback = 0.55 + nextChallenge.reduce(0.0, +)
                armEchoLockout(at: timestamp, playbackSec: pausePlusPlayback)
                phase = .awaitingChallenge(targetDelays: nextChallenge, level: nextIdx + 1)
                return .playWin(streak: streak, nextChallenge: nextChallenge, level: nextIdx + 1)
            } else {
                streak = 0
                phase = .listening
                armEchoLockout(at: timestamp, playbackSec: 0.25)
                return .playMissNudge
            }
        }

        // Mirror user rhythm cleanly ("раз-два -> раз-два"), then every 2 exchanges challenge back!
        echoExchangesSinceChallenge += 1
        var challenge: [Double]? = nil
        var nextLevel = roundCount + 1
        if echoExchangesSinceChallenge >= 2 && captured.count <= 2 {
            echoExchangesSinceChallenge = 0
            let idx = min(Self.challengeBank.count - 1, roundCount)
            challenge = Self.challengeBank[idx]
            nextLevel = idx + 1
            roundCount += 1
        }

        let echoDur = captured.reduce(0.0, +)
        let challengeGap = challenge != nil ? 0.52 : 0.0
        let challengeDur = challenge?.reduce(0.0, +) ?? 0.0
        armEchoLockout(at: timestamp, playbackSec: echoDur + challengeGap + challengeDur)

        if let challenge {
            phase = .awaitingChallenge(targetDelays: challenge, level: nextLevel)
        } else {
            phase = .echoing
        }
        return .playEcho(delays: captured, challengeAfter: challenge, level: nextLevel)
    }
}

// MARK: - LivingDeskEngine (Background Living Features, Lid Detents, Click Echo & Smart Hooks)

/// Coordinates playful everyday haptic presence when V8Deck lives in the top-right Menu Bar:
/// 1) Knock Rhythm Duel (`SPUIMU` -> echo + counter-challenge with strict anti-self-echo lockout)
/// 2) Hinge / Lid Watchmaker Detents + Open/Peek/Close feel
/// 3) Trackpad Click / Force-Click mechanical texture echo
/// 4) Idle wake greeting, MagSafe AC chime & Standby Silence Guarantee (mic/clamshell/sleep)
final class LivingDeskEngine: ObservableObject {
    @Published var enabled: Bool = true { didSet { UserDefaults.standard.set(enabled, forKey: "v8.living.enabled") } }
    @Published var knockDuelEnabled: Bool = true { didSet { UserDefaults.standard.set(knockDuelEnabled, forKey: "v8.living.knockDuel") } }
    @Published var hingeFeelEnabled: Bool = true { didSet { UserDefaults.standard.set(hingeFeelEnabled, forKey: "v8.living.hingeFeel") } }
    @Published var clickEchoEnabled: Bool = true { didSet { UserDefaults.standard.set(clickEchoEnabled, forKey: "v8.living.clickEcho") } }
    @Published var autoAmbientEnabled: Bool = true { didSet { UserDefaults.standard.set(autoAmbientEnabled, forKey: "v8.living.ambient") } }
    @Published var clickTexture: ClickTexture = .mech { didSet { UserDefaults.standard.set(clickTexture.rawValue, forKey: "v8.living.clickTex") } }
    @Published var quietMuted: Bool = false

    @Published private(set) var duelPhase: KnockDuelPhase = .listening
    @Published private(set) var duelStreak: Int = 0
    @Published private(set) var beatDots: [Bool] = [false, false, false, false]
    @Published private(set) var statusText: String = "Готовий гратись"
    @Published private(set) var silencedReason: String? = nil

    let stateMachine = KnockDuelStateMachine()

    private let playQueue = DispatchQueue(label: "com.local.v8deck.living-play", qos: .userInteractive)
    private var tickTimer: DispatchSourceTimer?
    private var leaseProvider: (() -> MotorLease?)?
    private var isExternalBusy: (() -> Bool)?
    private var quietScaleProvider: (() -> Double)?
    private weak var sensorHub: SensorHub?

    private var cachedLease: MotorLease?
    private var lastLidDetentBucket: Int?
    private var lastLidDetentTime: Double = 0
    private var lastClickEchoNs: UInt64 = 0
    private var lastTouchActivityTime: Double = Date().timeIntervalSinceReferenceDate
    private var prevACPower: Bool?
    private var didWarnLowBattery: Bool = false
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var flashGeneration: Int = 0

    init() {
        let d = UserDefaults.standard
        if d.object(forKey: "v8.living.enabled") != nil { enabled = d.bool(forKey: "v8.living.enabled") }
        if d.object(forKey: "v8.living.knockDuel") != nil { knockDuelEnabled = d.bool(forKey: "v8.living.knockDuel") }
        if d.object(forKey: "v8.living.hingeFeel") != nil { hingeFeelEnabled = d.bool(forKey: "v8.living.hingeFeel") }
        if d.object(forKey: "v8.living.clickEcho") != nil { clickEchoEnabled = d.bool(forKey: "v8.living.clickEcho") }
        if d.object(forKey: "v8.living.ambient") != nil { autoAmbientEnabled = d.bool(forKey: "v8.living.ambient") }
        if let tex = d.string(forKey: "v8.living.clickTex"), let parsed = ClickTexture(rawValue: tex) {
            clickTexture = parsed
        }
    }

    deinit {
        stopMonitors()
    }

    func attach(
        sensorHub: SensorHub,
        leaseProvider: @escaping () -> MotorLease?,
        isExternalBusy: @escaping () -> Bool,
        quietScaleProvider: @escaping () -> Double
    ) {
        self.sensorHub = sensorHub
        self.leaseProvider = leaseProvider
        self.isExternalBusy = isExternalBusy
        self.quietScaleProvider = quietScaleProvider
        startMonitors()
    }

    func launchChallenge() {
        guard canPerformOutput(frame: sensorHub?.latestFrame) else { return }
        let now = Self.monoSec()
        let pattern = stateMachine.startDirectChallenge(at: now)
        syncPublishedDuel()
        setStatus("Мій ритм (\(pattern.count + 1) уд.) — повторюй!")
        playKnockSequence(delays: pattern, pitchHz: 840.0, emphasizeFirst: true)
    }

    func resetDuel() {
        stateMachine.reset()
        syncPublishedDuel()
        clearBeats()
        setStatus("Скинуто · стукни 1–3 рази")
    }

    func previewClickTexture(_ texture: ClickTexture) {
        clickTexture = texture
        playClickTone(texture: texture, pressure: 0.45, deep: false)
    }

    func ingest(frame: SensorFrame) {
        updateSilenceState(frame: frame)

        // Track idle wake timer from touch activity
        let now = Self.monoSec()
        if !frame.touches.isEmpty {
            let idleFor = now - lastTouchActivityTime
            lastTouchActivityTime = now
            if idleFor >= 45.0, autoAmbientEnabled, canPerformOutput(frame: frame) {
                setStatus("Прокинулись!")
                playWakePurr()
            }
        }

        // Power transition hook
        if let prevAC = prevACPower, prevAC != frame.onACPower {
            if frame.onACPower, autoAmbientEnabled, canPerformOutput(frame: frame) {
                setStatus("MagSafe підключено")
                playChargerChime()
            }
        }
        prevACPower = frame.onACPower

        if frame.batteryPercent <= 18 && !didWarnLowBattery {
            didWarnLowBattery = true
            if autoAmbientEnabled, canPerformOutput(frame: frame) {
                setStatus("Батарея \(frame.batteryPercent)%")
                playSequence([(420.0, 26, 0.35), (240.0, 38, 0.25)], gapMs: 75)
            }
        } else if frame.batteryPercent >= 25 {
            didWarnLowBattery = false
        }

        // Hinge / Lid 10-degree watchmaker detents
        guard hingeFeelEnabled, let lidDeg = frame.lidDeg, canPerformOutput(frame: frame) else {
            if let lid = frame.lidDeg { lastLidDetentBucket = Int((lid / 10.0).rounded()) }
            return
        }
        let bucket = Int((lidDeg / 10.0).rounded())
        if let prev = lastLidDetentBucket {
            if bucket != prev, abs(frame.lidVel) > 5.0, lidDeg >= 8.0, (now - lastLidDetentTime) >= 0.055 {
                lastLidDetentBucket = bucket
                lastLidDetentTime = now
                let hz = min(1950.0, max(380.0, 520.0 + Double(bucket) * 24.0))
                playClick([(hz, 1.0), (140.0, 0.3)], ms: 5.5, level: 0.30)
                setStatus("Кришка \(Int(lidDeg.rounded()))°")
            }
        } else {
            lastLidDetentBucket = bucket
        }
    }

    func handle(event: SensorEvent) {
        let frame = sensorHub?.latestFrame
        let now = Self.monoSec()

        switch event {
        case .knockPattern(let delays, _):
            guard knockDuelEnabled, canPerformOutput(frame: frame) else { return }
            lastTouchActivityTime = now
            if let action = stateMachine.ingestKnockPattern(delays: delays, at: now) {
                executeDuelAction(action)
            } else {
                flashBeatDots(count: min(4, delays.count + 1), colorResetDelay: 0.55)
            }

        case .tap(_, let pressure):
            guard clickEchoEnabled, canPerformOutput(frame: frame) else { return }
            triggerDedupedClick(pressure: pressure, deep: false)

        case .forcePress(_, let pressure):
            guard clickEchoEnabled, canPerformOutput(frame: frame) else { return }
            triggerDedupedClick(pressure: max(0.85, pressure), deep: true)

        case .lidOpened:
            guard hingeFeelEnabled, canPerformOutput(frame: frame) else { return }
            setStatus("Привіт! Кришку відкрито")
            playSequence([(440.0, 14, 0.30), (659.0, 14, 0.35), (988.0, 18, 0.40)], gapMs: 55)

        case .lidPeek:
            guard hingeFeelEnabled, canPerformOutput(frame: frame) else { return }
            setStatus("Підглядаєш?")
            playSequence([(587.0, 12, 0.28), (880.0, 14, 0.32)], gapMs: 70)

        case .lidClosing:
            guard hingeFeelEnabled, canPerformOutput(frame: frame) else { return }
            setStatus("До зустрічі")
            playSequence([(320.0, 16, 0.26), (180.0, 24, 0.22)], gapMs: 65)

        default:
            break
        }
    }

    // MARK: - Internals

    private func startMonitors() {
        if tickTimer == nil {
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now() + .milliseconds(80), repeating: .milliseconds(60), leeway: .milliseconds(15))
            t.setEventHandler { [weak self] in
                guard let self else { return }
                let now = Self.monoSec()
                if let action = self.stateMachine.tick(at: now),
                   self.knockDuelEnabled,
                   self.canPerformOutput(frame: self.sensorHub?.latestFrame) {
                    self.executeDuelAction(action)
                }
                self.syncPublishedDuel()
            }
            tickTimer = t
            t.resume()
        }

        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] ev in
                self?.handleMouseClickEvent(ev)
            }
        }
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] ev in
                self?.handleMouseClickEvent(ev)
                return ev
            }
        }
    }

    private func stopMonitors() {
        tickTimer?.cancel()
        tickTimer = nil
        if let g = globalMouseMonitor { NSEvent.removeMonitor(g); globalMouseMonitor = nil }
        if let l = localMouseMonitor { NSEvent.removeMonitor(l); localMouseMonitor = nil }
    }

    private func handleMouseClickEvent(_ ev: NSEvent) {
        guard clickEchoEnabled, canPerformOutput(frame: sensorHub?.latestFrame) else { return }
        let p = max(0.35, Double(ev.pressure))
        triggerDedupedClick(pressure: p, deep: ev.pressure > 0.72)
    }

    private func triggerDedupedClick(pressure: Double, deep: Bool) {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        guard nowNs &- lastClickEchoNs >= 90_000_000 else { return }
        lastClickEchoNs = nowNs
        playClickTone(texture: clickTexture, pressure: pressure, deep: deep)
        setStatus("Клац · \(clickTexture.rawValue)")
    }

    private func playClickTone(texture: ClickTexture, pressure: Double, deep: Bool) {
        let strength = min(0.85, max(0.26, 0.34 + pressure * 0.42))
        switch texture {
        case .mech:
            if deep {
                playClick([(135.0, 0.45), (1420.0, 0.55)], ms: 9.0, level: strength)
            } else {
                playClick([(210.0, 0.35), (1780.0, 0.65)], ms: 6.0, level: strength * 0.85)
            }
        case .typewriter:
            if deep {
                playClick([(290.0, 0.50), (1320.0, 0.50)], ms: 11.0, level: strength)
            } else {
                playClick([(360.0, 0.40), (1480.0, 0.60)], ms: 8.5, level: strength * 0.90)
            }
        case .bubble:
            if deep {
                playSequence([(580.0, 9, strength * 0.75), (988.0, 11, strength)], gapMs: 18)
            } else {
                playClick([(740.0, 0.50), (1180.0, 0.50)], ms: 9.5, level: strength * 0.80)
            }
        }
    }

    private func executeDuelAction(_ action: KnockDuelAction) {
        syncPublishedDuel()
        switch action {
        case .playEcho(let delays, let challengeAfter, let level):
            let beats = delays.count + 1
            if let challenge = challengeAfter {
                setStatus("Повторюю \(beats) → мій виклик \(challenge.count + 1) уд.!")
                playKnockThenChallenge(echo: delays, challenge: challenge, level: level)
            } else {
                setStatus("Відстукую \(beats) \(beats == 1 ? "раз" : "рази")!")
                playKnockSequence(delays: delays, pitchHz: 680.0, emphasizeFirst: false)
            }

        case .playWin(let streak, let nextChallenge, let level):
            setStatus("Влучно! Серія x\(streak) → рівень \(level)")
            playWinThenNextChallenge(streak: streak, nextChallenge: nextChallenge)

        case .playMissNudge:
            setStatus("Трохи мимо ритму — спробуй ще!")
            playSequence([(240.0, 14, 0.42), (185.0, 22, 0.46)], gapMs: 95)
            clearBeats()
        }
    }

    private func playKnockSequence(delays: [Double], pitchHz: Double, emphasizeFirst: Bool) {
        playQueue.async { [weak self] in
            guard let self else { return }
            self.armHardwareLockoutWindow(totalSec: delays.reduce(0.0, +) + 0.25)
            let count = delays.count + 1
            for i in 0..<count {
                let isFirst = (i == 0 && emphasizeFirst)
                let hz = isFirst ? (pitchHz * 1.18) : pitchHz
                self.playClick([(hz, 0.55), (190.0, 0.45)], ms: 10.0, level: isFirst ? 0.78 : 0.65)
                DispatchQueue.main.async { self.lightBeatDot(index: i % 4) }
                if i < delays.count {
                    Thread.sleep(forTimeInterval: delays[i])
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { self.clearBeats() }
        }
    }

    private func playKnockThenChallenge(echo: [Double], challenge: [Double], level: Int) {
        playQueue.async { [weak self] in
            guard let self else { return }
            let total = echo.reduce(0.0, +) + 0.52 + challenge.reduce(0.0, +) + 0.25
            self.armHardwareLockoutWindow(totalSec: total)

            for i in 0..<(echo.count + 1) {
                self.playClick([(680.0, 0.55), (190.0, 0.45)], ms: 10.0, level: 0.64)
                DispatchQueue.main.async { self.lightBeatDot(index: i % 4) }
                if i < echo.count { Thread.sleep(forTimeInterval: echo[i]) }
            }

            Thread.sleep(forTimeInterval: 0.52)
            DispatchQueue.main.async { self.clearBeats() }

            for i in 0..<(challenge.count + 1) {
                let hz = i == 0 ? 988.0 : 840.0
                self.playClick([(hz, 0.60), (220.0, 0.40)], ms: 10.5, level: 0.76)
                DispatchQueue.main.async { self.lightBeatDot(index: i % 4) }
                if i < challenge.count { Thread.sleep(forTimeInterval: challenge[i]) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.40) { self.clearBeats() }
        }
    }

    private func playWinThenNextChallenge(streak: Int, nextChallenge: [Double]?) {
        playQueue.async { [weak self] in
            guard let self else { return }
            let nextDur = nextChallenge?.reduce(0.0, +) ?? 0.0
            self.armHardwareLockoutWindow(totalSec: 0.60 + nextDur + 0.25)

            let notes: [Double] = [784.0, 988.0, 1175.0, 1480.0]
            for (idx, hz) in notes.enumerated() {
                self.playClick([(hz, 0.8), (hz * 0.5, 0.2)], ms: 14.0, level: 0.55)
                DispatchQueue.main.async { self.lightBeatDot(index: idx % 4) }
                Thread.sleep(forTimeInterval: 0.055)
            }

            if let nextChallenge {
                Thread.sleep(forTimeInterval: 0.38)
                DispatchQueue.main.async { self.clearBeats() }
                for i in 0..<(nextChallenge.count + 1) {
                    self.playClick([(i == 0 ? 1040.0 : 860.0, 0.6), (220.0, 0.4)], ms: 10.0, level: 0.75)
                    DispatchQueue.main.async { self.lightBeatDot(index: i % 4) }
                    if i < nextChallenge.count { Thread.sleep(forTimeInterval: nextChallenge[i]) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.40) { self.clearBeats() }
        }
    }

    private func armHardwareLockoutWindow(totalSec: Double) {
        stateMachine.armEchoLockout(at: Self.monoSec(), playbackSec: totalSec)
    }

    private func playWakePurr() {
        playSequence([(320.0, 18, 0.28), (480.0, 16, 0.32), (640.0, 14, 0.24)], gapMs: 65)
    }

    private func playChargerChime() {
        playSequence([(587.0, 14, 0.36), (740.0, 14, 0.40), (988.0, 18, 0.46)], gapMs: 65)
    }

    private func playSequence(_ notes: [(hz: Double, ms: Double, level: Double)], gapMs: Int) {
        playQueue.async { [weak self] in
            guard let self else { return }
            for (idx, n) in notes.enumerated() {
                self.playClick([(n.hz, 1.0)], ms: n.ms, level: n.level)
                if idx + 1 < notes.count {
                    Thread.sleep(forTimeInterval: Double(gapMs) / 1000.0)
                }
            }
        }
    }

    private func playClick(_ tones: [(hz: Double, amp: Double)], ms: Double, level: Double) {
        guard let lease = resolveLease() else { return }
        let quietScale = quietScaleProvider?() ?? 1.0
        let finalLevel = Float(min(1.0, max(0.0, level * quietScale)))
        guard finalLevel > 0.001 else { return }
        let safeTones = ResonanceGuard.normalizeTones(tones.map {
            (ResonanceGuard.avoidDeadSpots($0.hz, clampRange: 55.0...2250.0), $0.amp)
        })
        lease.play(safeTones, ms: ms, level: finalLevel)
    }

    private func resolveLease() -> MotorLease? {
        if let busy = isExternalBusy, busy() { return nil }
        if let existing = cachedLease, !existing.isRevoked {
            sensorHub?.activeMotorLease = existing
            return existing
        }
        guard let next = leaseProvider?(), !next.isRevoked else { return nil }
        cachedLease = next
        sensorHub?.activeMotorLease = next
        return next
    }

    private func canPerformOutput(frame: SensorFrame?) -> Bool {
        guard enabled, !quietMuted else { return false }
        if let busy = isExternalBusy, busy() { return false }
        if sensorHub?.isAsleep == true { return false }
        if let frame {
            if frame.micActive { return false }
            if let lid = frame.lidDeg, lid < 5.0 { return false }
            if frame.thermalState == .critical { return false }
        }
        return true
    }

    private func updateSilenceState(frame: SensorFrame) {
        let reason: String?
        if quietMuted {
            reason = "Пауза (Тиша)"
        } else if !enabled {
            reason = "Живий фон вимкнено"
        } else if frame.micActive {
            reason = "Тиша · Мікрофон активний"
        } else if let lid = frame.lidDeg, lid < 5.0 {
            reason = "Тиша · Кришка закрита"
        } else if isExternalBusy?() == true {
            reason = "Керує Двигун / Режим"
        } else {
            reason = nil
        }
        if silencedReason != reason {
            DispatchQueue.main.async { self.silencedReason = reason }
        }
    }

    private func syncPublishedDuel() {
        let phase = stateMachine.phase
        let streak = stateMachine.streak
        DispatchQueue.main.async {
            if self.duelPhase != phase { self.duelPhase = phase }
            if self.duelStreak != streak { self.duelStreak = streak }
        }
    }

    private func lightBeatDot(index: Int) {
        guard (0..<4).contains(index) else { return }
        beatDots[index] = true
    }

    private func flashBeatDots(count: Int, colorResetDelay: Double) {
        flashGeneration += 1
        let gen = flashGeneration
        var next = [false, false, false, false]
        for i in 0..<min(4, count) { next[i] = true }
        beatDots = next
        DispatchQueue.main.asyncAfter(deadline: .now() + colorResetDelay) { [weak self] in
            guard let self, self.flashGeneration == gen else { return }
            self.beatDots = [false, false, false, false]
        }
    }

    private func clearBeats() {
        DispatchQueue.main.async {
            self.beatDots = [false, false, false, false]
        }
    }

    private func setStatus(_ text: String) {
        DispatchQueue.main.async { self.statusText = text }
    }

    private static func monoSec() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }
}
