import AppKit
import Combine
import SwiftUI

// MARK: - BotLab Engine (All 6 Modes with Touchpad + Force Touch Pressure Support)

final class BotLabEngine: ObservableObject {
    @Published var kind: BotLabKind = .airlock
    @Published var snapshot: LabVisualSnapshot = LabVisualSnapshot(
        kind: .airlock,
        title: BotLabKind.airlock.rawValue,
        subtitle: "Кришка / дотик: скрип і 10° детенти · Force Touch: магнітний тиск"
    )
    @Published var muted: Bool = false

    private var lock = os_unfair_lock()
    private var lease: MotorLeaseHandling?
    private var worker: Thread?
    private var stopFlag = false

    // Shared live sensor state
    private var currentKind: BotLabKind = .airlock
    private var maxPressure: Double = 0.0
    private var touchDown: Bool = false
    private var touchX: Double = 0.5
    private var touchY: Double = 0.5
    private var prevTouchY: Double = 0.5
    private var touchVelY: Double = 0.0
    private var lidDeg: Double = 85.0
    private var lidVel: Double = 0.0
    private var rollDeg: Double = 0.0
    private var pitchDeg: Double = 0.0
    private var yawAccumDeg: Double = 0.0
    private var clamshellClosed: Bool = false
    private var micActive: Bool = false
    private var thermalState: ProcessInfo.ThermalState = .nominal

    // Mode 1: Airlock
    private var lastDetentBucket: Int = 8
    private var airlockSealed: Bool = false

    // Mode 2: FidgetSafe
    private var safeCode: [Int] = [18, 42, 7]
    private var safeStage: Int = 0
    private var safeDialPos: Int = 0
    private var lastDialPos: Int = 0
    private var safeUnlocked: Bool = false
    private var lastForceBoltTime: Double = 0

    // Mode 3: Accordion
    private var bellowsPressure: Double = 0.0

    // Mode 4: SpiritLevel
    private var refRollDeg: Double = 0.0
    private var refPitchDeg: Double = 0.0
    private var ballX: Double = 0.0
    private var ballY: Double = 0.0
    private var ballVx: Double = 0.0
    private var ballVy: Double = 0.0
    private var wasForceZeroed: Bool = false
    private var wallHitCooldown: Double = 0.0

    // Mode 5: PlantHunt
    private var targetAngleDeg: Double = 42.0
    private var targetLidDeg: Double = 95.0
    private var targetTouchX: Double = 0.72
    private var targetTouchY: Double = 0.34
    private var plantFound: Bool = false
    private var nextSonarTime: Double = 0.0

    // Mode 6: Typewriter
    private var strikeCount: Int = 0
    private var pendingKeyStrike: Double? = nil

    func activate(lease: MotorLeaseHandling) {
        deactivate()
        os_unfair_lock_lock(&lock)
        self.lease = lease
        self.stopFlag = false
        os_unfair_lock_unlock(&lock)

        let thread = Thread { [weak self] in
            self?.runLoop()
        }
        thread.name = "com.v8deck.lab.engine"
        thread.qualityOfService = .userInteractive
        os_unfair_lock_lock(&lock)
        self.worker = thread
        os_unfair_lock_unlock(&lock)
        thread.start()
        publishSnapshot()
    }

    func deactivate() {
        os_unfair_lock_lock(&lock)
        stopFlag = true
        let existing = worker
        worker = nil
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

    func selectMode(_ newKind: BotLabKind) {
        kind = newKind
        os_unfair_lock_lock(&lock)
        currentKind = newKind
        resetModeStateLocked(newKind)
        os_unfair_lock_unlock(&lock)
        publishSnapshot()
    }

    func resetCurrentMode() {
        os_unfair_lock_lock(&lock)
        resetModeStateLocked(currentKind)
        os_unfair_lock_unlock(&lock)
        publishSnapshot()
    }

    func triggerTypewriterStroke(pressure: Double? = nil) {
        os_unfair_lock_lock(&lock)
        let p = pressure ?? max(0.25, maxPressure)
        pendingKeyStrike = min(1.0, max(0.10, p))
        os_unfair_lock_unlock(&lock)
    }

    func updateTouchpad(normalizedPoint: CGPoint, pressure: Double, touching: Bool, isTap: Bool) {
        let nx = min(1.0, max(0.0, Double(normalizedPoint.x)))
        let ny = min(1.0, max(0.0, Double(normalizedPoint.y)))
        let clampedP = min(1.0, max(0.0, pressure))

        os_unfair_lock_lock(&lock)
        let wasDown = touchDown
        touchDown = touching
        prevTouchY = touchY
        touchX = nx
        touchY = ny
        touchVelY = (ny - prevTouchY) * 60.0
        maxPressure = touching ? clampedP : 0.0

        switch currentKind {
        case .airlock:
            if touching {
                let newDeg = (1.0 - ny) * 110.0
                lidVel = (newDeg - lidDeg) * 14.0
                lidDeg = newDeg
            } else {
                lidVel *= 0.6
            }
        case .fidgetSafe:
            if touching {
                let angle = atan2(ny - 0.5, nx - 0.5)
                let deg = ((angle * 180.0 / .pi) + 360.0).truncatingRemainder(dividingBy: 360.0)
                safeDialPos = Int((deg / 6.0).rounded()) % 60
            }
        case .accordion:
            if touching {
                bellowsPressure = max(bellowsPressure, max(min(1.0, abs(touchVelY) / 14.0), clampedP))
            }
        case .spiritLevel:
            if touching {
                // Allow virtual tilting via touchpad drag in addition to IMU
                rollDeg = (nx - 0.5) * 24.0
                pitchDeg = (ny - 0.5) * 24.0
            }
        case .plantHunt:
            if touching {
                yawAccumDeg = nx * 180.0
                lidDeg = (1.0 - ny) * 140.0
            }
        case .typewriter:
            if (touching && !wasDown) || isTap {
                pendingKeyStrike = max(0.20, clampedP)
            }
        }
        os_unfair_lock_unlock(&lock)
    }

    func ingest(frame: SensorFrame) {
        os_unfair_lock_lock(&lock)
        if let ld = frame.lidDeg {
            lidDeg = ld
            lidVel = frame.lidVel
            clamshellClosed = ld < 5.0
        }
        if frame.imuConnected {
            rollDeg = frame.rollDeg
            pitchDeg = frame.pitchDeg
            yawAccumDeg = (yawAccumDeg + frame.yawDeltaDeg).truncatingRemainder(dividingBy: 360.0)
        }
        micActive = frame.micActive
        thermalState = frame.thermalState
        if let primary = frame.touches.first(where: { $0.down }) {
            touchDown = true
            prevTouchY = touchY
            touchX = Double(primary.x)
            touchY = Double(primary.y)
            touchVelY = (touchY - prevTouchY) * 60.0
            let sizeP = min(1.0, max(0.0, (Double(primary.size) - 0.8) / 2.4))
            maxPressure = max(frame.maxPressure, max(Double(primary.pressure), sizeP))
            if currentKind == .fidgetSafe {
                let angle = atan2(touchY - 0.5, touchX - 0.5)
                let deg = ((angle * 180.0 / .pi) + 360.0).truncatingRemainder(dividingBy: 360.0)
                safeDialPos = Int((deg / 6.0).rounded()) % 60
            }
        } else {
            maxPressure = max(0.0, frame.maxPressure)
        }
        os_unfair_lock_unlock(&lock)
    }

    func handle(event: SensorEvent) {
        os_unfair_lock_lock(&lock)
        switch event {
        case .knock:
            if currentKind == .typewriter {
                pendingKeyStrike = max(0.35, maxPressure)
            }
        case .forcePress(_, let pressure):
            maxPressure = max(maxPressure, pressure)
            if currentKind == .typewriter {
                pendingKeyStrike = pressure
            }
        case .lidNod:
            if currentKind == .plantHunt && plantFound {
                resetModeStateLocked(.plantHunt)
            }
        default:
            break
        }
        os_unfair_lock_unlock(&lock)
    }

    private func resetModeStateLocked(_ mode: BotLabKind) {
        switch mode {
        case .airlock:
            lastDetentBucket = Int((lidDeg / 10.0).rounded())
            airlockSealed = lidDeg < 5.0
        case .fidgetSafe:
            safeCode = [18, 42, 7]
            safeStage = 0
            safeUnlocked = false
            lastDialPos = safeDialPos
        case .accordion:
            bellowsPressure = 0.0
        case .spiritLevel:
            refRollDeg = rollDeg
            refPitchDeg = pitchDeg
            ballX = 0
            ballY = 0
            ballVx = 0
            ballVy = 0
        case .plantHunt:
            targetAngleDeg = Double.random(in: 20...160)
            targetLidDeg = Double.random(in: 55...120)
            targetTouchX = Double.random(in: 0.20...0.82)
            targetTouchY = Double.random(in: 0.20...0.82)
            plantFound = false
            nextSonarTime = 0
        case .typewriter:
            strikeCount = 0
            pendingKeyStrike = nil
        }
    }

    private func isStopped() -> Bool {
        os_unfair_lock_lock(&lock)
        let s = stopFlag || (lease?.isRevoked ?? true)
        os_unfair_lock_unlock(&lock)
        return s || Thread.current.isCancelled
    }

    private func playSafe(_ rawTones: [(hz: Double, amp: Double)], ms: Double, level: Double) {
        os_unfair_lock_lock(&lock)
        let activeLease = lease
        let silent = muted || clamshellClosed || micActive || thermalState == .critical
        let thermalScale = thermalState == .serious ? 0.65 : 1.0
        os_unfair_lock_unlock(&lock)

        guard !silent, let activeLease, !activeLease.isRevoked else { return }
        let normalized = ResonanceGuard.normalizeTones(rawTones.map {
            (ResonanceGuard.avoidDeadSpots($0.hz, clampRange: 45.0...2300.0), $0.amp)
        })
        let clampedLevel = Float(min(1.0, max(0.0, level * thermalScale)))
        guard clampedLevel > 0.001 else { return }
        activeLease.play(normalized, ms: max(4.0, ms), level: clampedLevel)
    }

    private func runLoop() {
        var lastPublish = Date().timeIntervalSinceReferenceDate
        var stepSleepUs: useconds_t = 16000

        while !isStopped() {
            let now = Date().timeIntervalSinceReferenceDate
            os_unfair_lock_lock(&lock)
            let mode = currentKind
            os_unfair_lock_unlock(&lock)

            switch mode {
            case .airlock:
                stepSleepUs = stepAirlock()
            case .fidgetSafe:
                stepSleepUs = stepFidgetSafe(now: now)
            case .accordion:
                stepSleepUs = stepAccordion()
            case .spiritLevel:
                stepSleepUs = stepSpiritLevel(dt: 0.018)
            case .plantHunt:
                stepSleepUs = stepPlantHunt(now: now)
            case .typewriter:
                stepSleepUs = stepTypewriter()
            }

            if now - lastPublish >= 0.04 {
                lastPublish = now
                publishSnapshot()
            }
            usleep(stepSleepUs)
        }
    }

    // MARK: - 1. Airlock

    private func stepAirlock() -> useconds_t {
        os_unfair_lock_lock(&lock)
        let deg = lidDeg
        let vel = abs(lidVel)
        let p = maxPressure
        let bucket = Int((deg / 10.0).rounded())
        let detentCrossed = bucket != lastDetentBucket
        lastDetentBucket = bucket
        os_unfair_lock_unlock(&lock)

        if detentCrossed {
            let detentLevel = min(1.0, 0.72 + p * 0.28)
            playSafe([(900 - p * 220, 0.7), (150, 0.3)], ms: 12, level: detentLevel)
        } else if p >= 0.40 {
            // Force Touch clamps magnetic seal / pressurizes chamber hiss!
            let sealHz = 110.0 + p * 85.0
            let hiss = Double.random(in: 1620...1990)
            playSafe([(sealHz, 0.65), (hiss, 0.35)], ms: 18, level: min(1.0, 0.45 + p * 0.55))
            os_unfair_lock_lock(&lock)
            airlockSealed = true
            os_unfair_lock_unlock(&lock)
            return 22000
        } else if deg < 8.0 {
            // Pressure hiss near closed hatch
            playSafe([(Double.random(in: 1620...1980), 0.5), (Double.random(in: 1650...2100), 0.5)], ms: 8, level: 0.42)
            return 14000
        } else if vel > 4.0 {
            // Stick-slip cosmic hatch creak 20–120 Hz proportional to |θ̇|
            let jitter = Double.random(in: 0.85...1.15)
            playSafe([(466 * jitter, 0.55), (1319 * jitter, 0.30), (Double.random(in: 1620...1990), 0.15)], ms: 6, level: min(1.0, 0.45 + vel / 90.0))
            let rateHz = min(120.0, max(20.0, vel * 1.1))
            return useconds_t(1_000_000.0 / rateHz)
        } else {
            os_unfair_lock_lock(&lock)
            airlockSealed = false
            os_unfair_lock_unlock(&lock)
        }
        return 18000
    }

    // MARK: - 2. FidgetSafe

    private func stepFidgetSafe(now: Double) -> useconds_t {
        os_unfair_lock_lock(&lock)
        let pos = safeDialPos
        let changed = pos != lastDialPos
        lastDialPos = pos
        let p = maxPressure
        let stage = safeStage
        let target = safeCode[min(safeCode.count - 1, stage)]
        var unlocked = safeUnlocked
        let deg = lidDeg
        let boltReady = (now - lastForceBoltTime) > 0.35
        os_unfair_lock_unlock(&lock)

        if unlocked {
            if p >= 0.55 && boltReady {
                os_unfair_lock_lock(&lock)
                lastForceBoltTime = now
                os_unfair_lock_unlock(&lock)
                // Heavy vault handle bolt pull
                playSafe([(240, 0.7), (415, 0.3)], ms: 26, level: min(1.0, 0.65 + p * 0.35))
            } else if deg > 100.0 {
                playSafe([(784, 0.4), (988, 0.3), (1175, 0.3)], ms: 40, level: 0.85)
            }
            return 24000
        }

        if changed {
            let isTarget = abs(pos - target) <= 1
            if isTarget {
                // Deep tactile detent thunk on matching digit, weighted by Force Touch torque
                let thunkHz = 380.0 - p * 140.0
                let ms = 25.0 + p * 12.0
                playSafe([(thunkHz, 0.75), (thunkHz * 0.5, 0.25)], ms: ms, level: min(1.0, 0.75 + p * 0.25))

                os_unfair_lock_lock(&lock)
                if safeStage < safeCode.count - 1 {
                    safeStage += 1
                } else {
                    safeUnlocked = true
                    unlocked = true
                }
                os_unfair_lock_unlock(&lock)

                if unlocked {
                    playSafe([(784, 0.4), (988, 0.3), (1175, 0.3)], ms: 95, level: 0.95)
                }
            } else {
                // Crisp 6° dial tick; heavier click when Force Touch torque is applied
                let clickHz = 1200.0 - p * 380.0
                playSafe([(clickHz, 1.0)], ms: 8.0 + p * 6.0, level: min(1.0, 0.45 + p * 0.45))
            }
        } else if p >= 0.60 && boltReady {
            // Heavy torque handle probe at current dial position
            os_unfair_lock_lock(&lock)
            lastForceBoltTime = now
            os_unfair_lock_unlock(&lock)
            playSafe([(260 - p * 60, 0.7), (520, 0.3)], ms: 20, level: min(1.0, 0.55 + p * 0.45))
        }
        return 16000
    }

    // MARK: - 3. Accordion

    private func stepAccordion() -> useconds_t {
        os_unfair_lock_lock(&lock)
        let vel = abs(lidVel)
        let lidOpening = lidVel >= 0
        let touching = touchDown
        let x = touchX
        let y = touchY
        let p = maxPressure
        bellowsPressure = max(0.0, bellowsPressure * 0.85)
        let pump = max(min(1.0, vel / 60.0), max(bellowsPressure, touching ? max(0.25, p) : 0.0))
        os_unfair_lock_unlock(&lock)

        guard touching || vel > 3.0 else { return 20000 }

        let col = min(4, max(0, Int(x * 5.0)))
        let isTopRow = y < 0.5
        let upperMelody: [Double] = [784, 880, 988, 1175, 1319] // G5 A5 B5 D6 E6
        let bassPairs: [(Double, Double)] = [
            (392, 587), // G
            (262, 392), // C
            (294, 440), // D
            (330, 494), // Em
            (220, 330), // Am
        ]

        let tones: [(hz: Double, amp: Double)]
        let registerShift = lidOpening ? 1.0 : 0.5
        if isTopRow {
            let root = upperMelody[col] * (lidOpening ? 1.0 : 0.5)
            tones = [(root, 0.65), (root * 1.5, 0.35 + p * 0.25)]
        } else {
            let pair = bassPairs[col]
            tones = [(pair.0 * registerShift, 0.60), (pair.1 * registerShift, 0.40 + p * 0.25)]
        }

        let level = min(1.0, pump * (0.65 + p * 0.35))
        playSafe(tones, ms: 22, level: level)
        return 18000
    }

    // MARK: - 4. SpiritLevel

    private func stepSpiritLevel(dt: Double) -> useconds_t {
        os_unfair_lock_lock(&lock)
        let p = maxPressure
        if p >= 0.72 && !wasForceZeroed {
            // Force Touch zeroes/locks the reference plane (tare)
            wasForceZeroed = true
            refRollDeg = rollDeg
            refPitchDeg = pitchDeg
        } else if p < 0.45 {
            wasForceZeroed = false
        }

        let errRoll = rollDeg - refRollDeg
        let errPitch = pitchDeg - refPitchDeg
        let sensitivity = p >= 0.35 ? (1.0 + p * 1.8) : 1.0

        // Roll virtual marble inside [-1, 1] box
        ballVx = (ballVx + errRoll * 0.03 * dt) * 0.94
        ballVy = (ballVy + errPitch * 0.03 * dt) * 0.94
        ballX += ballVx
        ballY += ballVy

        var bouncedWallFreq: Double? = nil
        if ballX > 1.0 { ballX = 1.0; ballVx = -abs(ballVx) * 0.6; bouncedWallFreq = 784 }
        if ballX < -1.0 { ballX = -1.0; ballVx = abs(ballVx) * 0.6; bouncedWallFreq = 880 }
        if ballY > 1.0 { ballY = 1.0; ballVy = -abs(ballVy) * 0.6; bouncedWallFreq = 988 }
        if ballY < -1.0 { ballY = -1.0; ballVy = abs(ballVy) * 0.6; bouncedWallFreq = 1175 }

        let errMag = hypot(errRoll, errPitch)
        let active = touchDown || errMag > 0.2 || p > 0.1
        os_unfair_lock_unlock(&lock)

        if let wallHz = bouncedWallFreq {
            playSafe([(wallHz, 0.8), (140, 0.2)], ms: 28, level: 0.85)
            return 22000
        }

        guard active else { return 24000 }
        let detuneSemi = min(1.5, errMag * 0.08 * sensitivity)
        let f1 = 880.0
        let f2 = f1 * pow(2.0, detuneSemi / 12.0)
        let level = min(1.0, 0.45 + min(0.35, errMag * 0.04) + p * 0.25)
        playSafe([(f1, 0.5), (f2, 0.5)], ms: 24, level: level)
        return 20000
    }

    // MARK: - 5. PlantHunt

    private func stepPlantHunt(now: Double) -> useconds_t {
        os_unfair_lock_lock(&lock)
        let yaw = yawAccumDeg
        let deg = lidDeg
        let x = touchX
        let y = touchY
        let p = maxPressure
        let tYaw = targetAngleDeg
        let tLid = targetLidDeg
        let tX = targetTouchX
        let tY = targetTouchY
        let alreadyFound = plantFound
        let shouldPing = now >= nextSonarTime
        os_unfair_lock_unlock(&lock)

        let touchErr = hypot(x - tX, y - tY)
        let angleErr = min(abs(yaw - tYaw) / 90.0, touchErr * 1.4)
        let lidErr = abs(deg - tLid) / 70.0
        let closeness = max(0.0, min(1.0, 1.0 - (angleErr * 0.65 + lidErr * 0.35)))

        if closeness > 0.92 && !alreadyFound {
            os_unfair_lock_lock(&lock)
            plantFound = true
            os_unfair_lock_unlock(&lock)
            playSafe([(784, 0.35), (1175, 0.35), (1760, 0.30)], ms: 160, level: 1.0)
            return 45000
        }

        guard shouldPing else { return 18000 }
        let pingHzRate = 0.5 + closeness * 5.5 + p * 1.2
        os_unfair_lock_lock(&lock)
        nextSonarTime = now + (1.0 / pingHzRate)
        os_unfair_lock_unlock(&lock)

        // Force Touch widens & boosts radar ping gain
        let pitch = 988.0 + closeness * 988.0
        let pingMs = 18.0 + p * 26.0
        let level = min(1.0, 0.45 + closeness * 0.35 + p * 0.30)
        playSafe([(pitch, 0.8), (pitch * 0.5, p * 0.2)], ms: pingMs, level: level)
        return 18000
    }

    // MARK: - 6. Typewriter

    private func stepTypewriter() -> useconds_t {
        os_unfair_lock_lock(&lock)
        let strike = pendingKeyStrike
        pendingKeyStrike = nil
        let count = strikeCount
        os_unfair_lock_unlock(&lock)

        if let p = strike {
            let nextCount = count + 1
            os_unfair_lock_lock(&lock)
            strikeCount = nextCount >= 60 ? 0 : nextCount
            os_unfair_lock_unlock(&lock)

            // Force Touch pressure shifts key weight: light laptop tap -> heavy IBM Model M clack
            if p < 0.35 {
                playSafe([(1319, 0.7), (440, 0.3)], ms: 7, level: 0.48 + p * 0.4)
            } else if p < 0.70 {
                playSafe([(950, 0.65), (220, 0.35)], ms: 11, level: 0.68 + p * 0.3)
            } else {
                playSafe([(680, 0.50), (130, 0.30), (1865, 0.20)], ms: 16, level: min(1.0, 0.85 + p * 0.15))
            }

            if nextCount >= 60 {
                // Carriage bell (B6) + return zip
                usleep(28000)
                playSafe([(1976, 1.0)], ms: 65, level: 0.95)
                usleep(45000)
                playSafe([(380, 0.5), (988, 0.5)], ms: 85, level: 0.82)
            }
        }
        return 12000
    }

    private func publishSnapshot() {
        os_unfair_lock_lock(&lock)
        let mode = currentKind
        let p = maxPressure
        let deg = lidDeg
        let vel = lidVel
        let pos = safeDialPos
        let stage = safeStage
        let target = safeCode[min(safeCode.count - 1, stage)]
        let unlocked = safeUnlocked
        let sealed = airlockSealed
        let bx = ballX
        let by = ballY
        let errRoll = rollDeg - refRollDeg
        let errPitch = pitchDeg - refPitchDeg
        let found = plantFound
        let count = strikeCount
        let x = touchX
        let y = touchY
        let touchErr = hypot(x - targetTouchX, y - targetTouchY)
        os_unfair_lock_unlock(&lock)

        let snap: LabVisualSnapshot
        switch mode {
        case .airlock:
            snap = LabVisualSnapshot(
                kind: .airlock,
                title: mode.rawValue,
                subtitle: "Кут люка: \(Int(deg))° · Рух: \(Int(abs(vel)))°/с · Force: магнітний тиск",
                primaryMetric: "\(Int(deg))°",
                secondaryMetric: sealed ? "MAGLOCK SEAL" : "OPEN",
                progress: min(1.0, max(0.0, deg / 110.0)),
                pressure: p,
                activeAlert: sealed
            )
        case .fidgetSafe:
            snap = LabVisualSnapshot(
                kind: .fidgetSafe,
                title: mode.rawValue,
                subtitle: unlocked ? "СЕЙФ ВІДКРИТО! Тисніть Force Touch для важких засувів" : "Крути диск (етап \(stage + 1)/3) · Force Touch: важкий маховик",
                primaryMetric: String(format: "%02d", pos),
                secondaryMetric: unlocked ? "UNLOCKED" : "STAGE \(stage + 1)/3",
                progress: unlocked ? 1.0 : Double(stage) / 3.0,
                pressure: p,
                safeDialPos: pos,
                safeTargetPos: target,
                safeUnlocked: unlocked,
                activeAlert: abs(pos - target) <= 1
            )
        case .accordion:
            snap = LabVisualSnapshot(
                kind: .accordion,
                title: mode.rawValue,
                subtitle: "Верх: G-пентатоніка · Низ: акорди · Кришка/Force Touch: міх",
                primaryMetric: vel >= 0 ? "ВДИХ ↑" : "ВИДИХ ↓",
                secondaryMetric: "FORCE \(Int((p * 100).rounded()))%",
                progress: min(1.0, max(0.0, max(abs(vel) / 60.0, p))),
                pressure: p,
                ballX: x * 2.0 - 1.0,
                ballY: y * 2.0 - 1.0
            )
        case .spiritLevel:
            let err = hypot(errRoll, errPitch)
            snap = LabVisualSnapshot(
                kind: .spiritLevel,
                title: mode.rawValue,
                subtitle: "Биття 880 Гц = помилка нахилу · Force Touch: тара + точність",
                primaryMetric: String(format: "%.1f°", err),
                secondaryMetric: err < 0.4 ? "LEVEL ✓" : "DETUNE",
                progress: max(0.0, min(1.0, 1.0 - err / 15.0)),
                pressure: p,
                ballX: bx,
                ballY: by,
                activeAlert: err < 0.4
            )
        case .plantHunt:
            let closeness = max(0.0, min(1.0, 1.0 - touchErr * 1.4))
            snap = LabVisualSnapshot(
                kind: .plantHunt,
                title: mode.rawValue,
                subtitle: found ? "РОСЛИНУ ЗНАЙДЕНО! Натисніть Reset" : "Водіть пальцем/кришкою · Force Touch: підсилення радара",
                primaryMetric: found ? "FOUND!" : "\(Int((closeness * 100).rounded()))%",
                secondaryMetric: found ? "DIRECTIVE OK" : "SONAR",
                progress: found ? 1.0 : closeness,
                pressure: p,
                ballX: x * 2.0 - 1.0,
                ballY: y * 2.0 - 1.0,
                activeAlert: found
            )
        case .typewriter:
            let weightLabel = p < 0.35 ? "LIGHT SCISSOR" : (p < 0.70 ? "TACTILE" : "IBM MODEL M")
            snap = LabVisualSnapshot(
                kind: .typewriter,
                title: mode.rawValue,
                subtitle: "Тап/Force Touch змінює вагу клавіші · 60 ударів = дзінь каретки",
                primaryMetric: "\(count)/60",
                secondaryMetric: weightLabel,
                progress: Double(count) / 60.0,
                pressure: p,
                activeAlert: count >= 55
            )
        }

        DispatchQueue.main.async { [weak self] in
            self?.snapshot = snap
        }
    }
}

// MARK: - LabCanvasView (60 FPS Interactive Instrumentation)

struct LabCanvasView: View {
    @ObservedObject var lab: BotLabEngine

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            Canvas { ctx, size in
                let now = timeline.date.timeIntervalSinceReferenceDate
                drawLabScene(ctx: &ctx, size: size, snap: lab.snapshot, now: now)
            }
        }
        .overlay(
            TrackpadPressureOverlay { pt, pressure, touching, isTap, _ in
                lab.updateTouchpad(normalizedPoint: pt, pressure: pressure, touching: touching, isTap: isTap)
            }
        )
        .frame(height: 220)
        .background(Color(red: 0.05, green: 0.06, blue: 0.08))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
    }
}

private func drawLabScene(ctx: inout GraphicsContext, size: CGSize, snap: LabVisualSnapshot, now: TimeInterval) {
    let w = size.width
    let h = size.height
    let center = CGPoint(x: w * 0.5, y: h * 0.52)
    let cyan = Color(red: 0.35, green: 0.78, blue: 1.0)

    switch snap.kind {
    case .airlock:
        let r = min(w, h) * 0.30
        let hatchRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        ctx.stroke(Path(ellipseIn: hatchRect), with: .color(snap.activeAlert ? .orange : cyan), lineWidth: 4)
        for tick in 0..<12 {
            let a = Double(tick) * .pi / 6.0
            var p = Path()
            p.move(to: CGPoint(x: center.x + cos(a) * (r - 8), y: center.y + sin(a) * (r - 8)))
            p.addLine(to: CGPoint(x: center.x + cos(a) * (r + 4), y: center.y + sin(a) * (r + 4)))
            ctx.stroke(p, with: .color(.white.opacity(0.45)), lineWidth: 1.5)
        }
        let openAngle = snap.progress * .pi * 0.7
        var arm = Path()
        arm.move(to: center)
        arm.addLine(to: CGPoint(x: center.x + cos(openAngle - .pi / 2) * r * 0.85, y: center.y + sin(openAngle - .pi / 2) * r * 0.85))
        ctx.stroke(arm, with: .color(.orange), lineWidth: 5)

    case .fidgetSafe:
        let r = min(w, h) * 0.32
        let dialRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        ctx.stroke(Path(ellipseIn: dialRect), with: .color(snap.safeUnlocked ? .green : .white.opacity(0.35)), lineWidth: 3)
        for i in 0..<60 {
            let a = Double(i) / 60.0 * 2.0 * .pi - .pi / 2.0
            let len: Double = (i % 5 == 0) ? 10 : 5
            var tick = Path()
            tick.move(to: CGPoint(x: center.x + cos(a) * (r - len), y: center.y + sin(a) * (r - len)))
            tick.addLine(to: CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r))
            let color: Color = (i == snap.safeDialPos) ? .orange : .white.opacity(0.35)
            ctx.stroke(tick, with: .color(color), lineWidth: i == snap.safeDialPos ? 3 : 1)
        }
        let pointerA = Double(snap.safeDialPos) / 60.0 * 2.0 * .pi - .pi / 2.0
        var hand = Path()
        hand.move(to: center)
        hand.addLine(to: CGPoint(x: center.x + cos(pointerA) * r * 0.72, y: center.y + sin(pointerA) * r * 0.72))
        ctx.stroke(hand, with: .color(snap.activeAlert ? .green : .orange), lineWidth: 3.5)

    case .accordion:
        let padW = w * 0.78
        let padH = h * 0.56
        let originX = (w - padW) * 0.5
        let originY = (h - padH) * 0.52
        let cellW = padW / 5.0
        let cellH = padH / 2.0
        let labelsTop = ["G5", "A5", "B5", "D6", "E6"]
        let labelsBot = ["G", "C", "D", "Em", "Am"]
        let activeCol = min(4, max(0, Int(((snap.ballX + 1.0) * 0.5) * 5.0)))
        let activeTop = snap.ballY < 0
        for row in 0..<2 {
            for col in 0..<5 {
                let rect = CGRect(x: originX + Double(col) * cellW + 4, y: originY + Double(row) * cellH + 4, width: cellW - 8, height: cellH - 8)
                let isHit = (col == activeCol) && ((row == 0) == activeTop) && snap.progress > 0.05
                ctx.fill(Path(roundedRect: rect, cornerRadius: 8), with: .color(isHit ? cyan.opacity(0.45) : .white.opacity(0.08)))
                ctx.stroke(Path(roundedRect: rect, cornerRadius: 8), with: .color(isHit ? cyan : .white.opacity(0.20)), lineWidth: 1.5)
                let label = row == 0 ? labelsTop[col] : labelsBot[col]
                ctx.draw(Text(label).font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundColor(.white), at: CGPoint(x: rect.midX, y: rect.midY))
            }
        }

    case .spiritLevel:
        let boxR = min(w, h) * 0.33
        let box = CGRect(x: center.x - boxR, y: center.y - boxR, width: boxR * 2, height: boxR * 2)
        ctx.stroke(Path(roundedRect: box, cornerRadius: 12), with: .color(snap.activeAlert ? .green : .white.opacity(0.3)), lineWidth: 2)
        let targetR = 16.0
        ctx.stroke(Path(ellipseIn: CGRect(x: center.x - targetR, y: center.y - targetR, width: targetR * 2, height: targetR * 2)), with: .color(.white.opacity(0.3)), lineWidth: 1)
        let bx = center.x + snap.ballX * (boxR - 14)
        let by = center.y + snap.ballY * (boxR - 14)
        let ballRect = CGRect(x: bx - 10, y: by - 10, width: 20, height: 20)
        ctx.fill(Path(ellipseIn: ballRect), with: .color(snap.activeAlert ? .green : .orange))

    case .plantHunt:
        let r = min(w, h) * 0.34
        for ring in [0.35, 0.68, 1.0] {
            let rr = r * ring
            ctx.stroke(Path(ellipseIn: CGRect(x: center.x - rr, y: center.y - rr, width: rr * 2, height: rr * 2)), with: .color(Color.green.opacity(0.28)), lineWidth: 1.2)
        }
        let sweepA = (now * (1.5 + snap.pressure * 2.5)).truncatingRemainder(dividingBy: .pi * 2.0)
        var sweep = Path()
        sweep.move(to: center)
        sweep.addLine(to: CGPoint(x: center.x + cos(sweepA) * r, y: center.y + sin(sweepA) * r))
        ctx.stroke(sweep, with: .color(.green.opacity(0.85)), lineWidth: 2.5)
        let blipR = 6.0 + snap.pressure * 8.0
        let bx = center.x + snap.ballX * r * 0.8
        let by = center.y + snap.ballY * r * 0.8
        ctx.fill(Path(ellipseIn: CGRect(x: bx - blipR, y: by - blipR, width: blipR * 2, height: blipR * 2)), with: .color(snap.activeAlert ? .green : cyan.opacity(0.85)))

    case .typewriter:
        let barW = w * 0.72
        let barRect = CGRect(x: (w - barW) * 0.5, y: center.y - 12, width: barW, height: 24)
        ctx.stroke(Path(roundedRect: barRect, cornerRadius: 6), with: .color(.white.opacity(0.25)), lineWidth: 1.5)
        let fillRect = CGRect(x: barRect.minX + 3, y: barRect.minY + 3, width: max(6, (barW - 6) * snap.progress), height: 18)
        ctx.fill(Path(roundedRect: fillRect, cornerRadius: 4), with: .color(snap.activeAlert ? .orange : cyan))
        ctx.draw(Text("CARRIAGE \(snap.primaryMetric) · \(snap.secondaryMetric)").font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundColor(.white), at: CGPoint(x: center.x, y: center.y - 32))
    }

    // Top HUD
    ctx.draw(
        Text("\(snap.title.uppercased()) · \(snap.primaryMetric)")
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundColor(cyan),
        at: CGPoint(x: 12, y: 14),
        anchor: .leading
    )
    ctx.draw(
        Text("\(snap.secondaryMetric) · FORCE \(Int((snap.pressure * 100).rounded()))%")
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundColor(snap.pressure >= 0.45 ? .orange : .white.opacity(0.6)),
        at: CGPoint(x: w - 12, y: 14),
        anchor: .trailing
    )
    ctx.draw(
        Text(snap.subtitle)
            .font(.system(size: 10, design: .monospaced))
            .foregroundColor(.white.opacity(0.5)),
        at: CGPoint(x: w * 0.5, y: h - 12),
        anchor: .center
    )
}
