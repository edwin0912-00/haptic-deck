import Darwin
import Foundation

// MARK: - Haptic Operating Modes

enum HapticMode: String, CaseIterable, Identifiable {
    case engine = "Двигун"
    case companion = "Компаньйон"
    case lab = "Бот-лаба"
    case presets = "Пресети"

    var id: String { rawValue }
}

// MARK: - Main Haptic Deck Controller

final class HapticDeckController: ObservableObject {
    @Published var activeMode: HapticMode = .engine
    @Published var selectedEngine: EngineProfile = allEngines[0]
    @Published var idleHz: Double = allEngines[0].defaultIdleHz
    @Published var gas: Double = 0.0
    @Published var running: Bool = false
    @Published var activeLabel: String = "STANDBY"
    @Published var externalTrackpad: Bool = false
    @Published var errorMessage: String? = nil
    @Published var liveRpm: Int = 0
    @Published var liveHz: Int = 54
    @Published var liveGear: Int = 1
    @Published var fsmState: EngineFSMState = .offManual
    @Published var quietProfile: QuietProfile = .garage
    @Published var mixerSettings = MixerSettings()
    @Published var autoCpuEnabled: Bool = false
    @Published var autoShiftEnabled: Bool = true
    @Published var cpuLoad: Double = 0.0
    @Published var boostPressure: Double = 0.0
    @Published var gyroLoad: Double = 0.0
    @Published var gyroBankBias: Double = 0.0
    @Published var environmentMuted: Bool = false

    let arbiter: MotorArbiter
    let fsm: EngineFSM
    let mixer: LayerMixer
    let cpuLoadSource: CPULoadSource
    let resonanceMap: ResonanceMap
    let mtBridge: MTBridge

    private var lock = os_unfair_lock()
    private var telemetry = LiveTelemetry()
    private var targetProfile: EngineProfile = allEngines[0]
    private var targetIdleHz: Double = allEngines[0].defaultIdleHz
    private var targetGas: Double = 0.0
    private var targetBoostPressure: Double = 0.0
    private var targetGyroLoad: Double = 0.0
    private var targetGyroBankBias: Double = 0.0
    private var targetQuietProfile: QuietProfile = .garage
    private var targetMixerSettings = MixerSettings()
    private var targetAutoCpuEnabled: Bool = false
    private var targetAutoShiftEnabled: Bool = true
    private var autoCpuConfig: AutoCPUConfig = .standard
    private var blipBoost: Double = 0.0

    private var activeLease: MotorLease?
    private var currentPresetLabel: String?
    private var ticksPerSecond: Double = 1e9

    init(
        arbiter: MotorArbiter = .shared,
        fsm: EngineFSM = EngineFSM(),
        resonanceMap: ResonanceMap = .shared,
        cpuLoadSource: CPULoadSource = CPULoadSource(),
        mtBridge: MTBridge = .shared
    ) {
        self.arbiter = arbiter
        self.fsm = fsm
        self.resonanceMap = resonanceMap
        self.mixer = LayerMixer(resonanceMap: resonanceMap)
        self.cpuLoadSource = cpuLoadSource
        self.mtBridge = mtBridge

        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        self.ticksPerSecond = 1e9 * Double(tb.denom) / Double(tb.numer)

        self.cpuLoadSource.onSample = { [weak self] snap in
            self?.handleCPUSample(snap)
        }
        self.cpuLoadSource.start()
    }

    deinit {
        shutdownImmediately()
    }

    // MARK: - Telemetry & Mode Management

    func snapshotTelemetry() -> LiveTelemetry {
        os_unfair_lock_lock(&lock)
        let copy = telemetry
        os_unfair_lock_unlock(&lock)
        return copy
    }

    func switchMode(_ mode: HapticMode) {
        if mode != .engine && activeMode == .engine && running && !activeLabel.hasPrefix("PRESET:") {
            stopImmediatelyForModeSwitch()
        }
        activeMode = mode
    }

    /// Allows Companion / BotLab controllers to take single-owner control of the haptic motor.
    func acquireExternalLease(for client: MotorClient) -> MotorLease? {
        guard ensureMotorOpen() else { return nil }
        let lease = arbiter.acquire(client)
        os_unfair_lock_lock(&lock)
        activeLease = lease
        currentPresetLabel = nil
        os_unfair_lock_unlock(&lock)
        return lease
    }

    // MARK: - Engine Controls

    func startEngine() {
        guard ensureMotorOpen() else { return }

        // Preserve any gas set before `startEngine()` (fixes Hold Gas from standby bug).
        os_unfair_lock_lock(&lock)
        let preservedGas = targetGas
        targetProfile = selectedEngine
        targetIdleHz = idleHz
        currentPresetLabel = nil
        blipBoost = max(blipBoost, 0.0)
        let existingLease = activeLease
        let alreadyInEngineLoop = existingLease?.client == .engine
            && existingLease?.isRevoked == false
            && fsm.state == .stopping
        os_unfair_lock_unlock(&lock)

        if alreadyInEngineLoop {
            os_unfair_lock_lock(&lock)
            fsm.startEngine(initialGas: preservedGas)
            os_unfair_lock_unlock(&lock)
            activeMode = .engine
            running = true
            gas = preservedGas
            activeLabel = selectedEngine.shortName.uppercased()
            errorMessage = nil
            return
        }

        let lease = arbiter.acquire(.engine)

        os_unfair_lock_lock(&lock)
        activeLease = lease
        targetProfile = selectedEngine
        targetIdleHz = idleHz
        targetGas = preservedGas
        fsm.startEngine(initialGas: preservedGas)
        telemetry = LiveTelemetry(
            crankDeg: 0,
            firingIdx: -1,
            rpm: 180,
            hz: idleHz,
            gas: preservedGas,
            boostPressure: targetBoostPressure,
            gear: 1,
            fsmState: fsm.state,
            cpuLoad: cpuLoadSource.snapshot().smoothedLoad,
            bankLeftHeat: 0,
            bankRightHeat: 0,
            shiftFlash: false,
            overrunPop: false,
            firingPulseTime: 0
        )
        os_unfair_lock_unlock(&lock)

        activeMode = .engine
        running = true
        gas = preservedGas
        fsmState = fsm.state
        liveGear = 1
        activeLabel = selectedEngine.shortName.uppercased()
        errorMessage = nil

        let thread = Thread { [weak self] in
            self?.runEngineLoop(lease: lease)
        }
        thread.qualityOfService = .userInteractive
        lease.bindWorkerThread(thread)
        thread.start()
    }

    func stop() {
        os_unfair_lock_lock(&lock)
        let lease = activeLease
        let isPreset = currentPresetLabel != nil || (lease?.client != .engine && lease != nil)
        let curState = fsm.state
        os_unfair_lock_unlock(&lock)

        if isPreset || lease == nil {
            stopImmediatelyForModeSwitch()
            return
        }

        if curState == .stopping || curState == .offManual || curState == .parkedAuto {
            // Second stop press acts as immediate kill.
            stopImmediatelyForModeSwitch()
            return
        }

        os_unfair_lock_lock(&lock)
        targetGas = 0.0
        blipBoost = 0.0
        fsm.stopEngine(parkedAuto: false)
        os_unfair_lock_unlock(&lock)

        gas = 0.0
        fsmState = .stopping
        activeLabel = "STOPPING"
    }

    func selectEngine(_ profile: EngineProfile) {
        selectedEngine = profile
        idleHz = profile.defaultIdleHz
        os_unfair_lock_lock(&lock)
        targetProfile = profile
        targetIdleHz = profile.defaultIdleHz
        os_unfair_lock_unlock(&lock)

        if running && !activeLabel.hasPrefix("PRESET:") {
            activeLabel = profile.shortName.uppercased()
        } else if !running {
            startEngine()
        }
    }

    func setIdleHz(_ hz: Double) {
        let clamped = min(160.0, max(30.0, hz.rounded()))
        idleHz = clamped
        os_unfair_lock_lock(&lock)
        targetIdleHz = clamped
        os_unfair_lock_unlock(&lock)
        if !running {
            liveHz = Int(clamped)
        }
    }

    func setGas(_ value: Double) {
        let clamped = min(1.0, max(0.0, value))
        gas = clamped
        os_unfair_lock_lock(&lock)
        targetGas = clamped
        os_unfair_lock_unlock(&lock)
    }

    func blip() {
        if !running || activeLabel.hasPrefix("PRESET:") {
            startEngine()
        }
        os_unfair_lock_lock(&lock)
        blipBoost = 0.96
        os_unfair_lock_unlock(&lock)
    }

    func shiftUp() {
        os_unfair_lock_lock(&lock)
        let changed = fsm.shiftUp(profile: targetProfile, boostPressure: targetBoostPressure)
        let g = fsm.gear
        os_unfair_lock_unlock(&lock)
        if changed {
            liveGear = g
        }
    }

    func shiftDown() {
        os_unfair_lock_lock(&lock)
        let changed = fsm.shiftDown(profile: targetProfile, boostPressure: targetBoostPressure)
        let g = fsm.gear
        os_unfair_lock_unlock(&lock)
        if changed {
            liveGear = g
        }
    }

    func setQuietProfile(_ profile: QuietProfile) {
        quietProfile = profile
        os_unfair_lock_lock(&lock)
        targetQuietProfile = profile
        os_unfair_lock_unlock(&lock)
    }

    func updateMixerSettings(_ settings: MixerSettings) {
        mixerSettings = settings
        os_unfair_lock_lock(&lock)
        targetMixerSettings = settings
        os_unfair_lock_unlock(&lock)
    }

    func setBandGain(_ band: MixerBand, gain: Double) {
        var next = mixerSettings
        var cfg = next.bands[band] ?? MixerBandConfig()
        cfg.gain = min(1.5, max(0.0, gain))
        next.bands[band] = cfg
        updateMixerSettings(next)
    }

    func setBandMuted(_ band: MixerBand, muted: Bool) {
        var next = mixerSettings
        var cfg = next.bands[band] ?? MixerBandConfig()
        cfg.muted = muted
        next.bands[band] = cfg
        updateMixerSettings(next)
    }

    func setBandSolo(_ band: MixerBand, solo: Bool) {
        var next = mixerSettings
        var cfg = next.bands[band] ?? MixerBandConfig()
        cfg.solo = solo
        next.bands[band] = cfg
        updateMixerSettings(next)
    }

    func setABLoopActive(_ active: Bool) {
        var next = mixerSettings
        next.abLoopActive = active
        updateMixerSettings(next)
    }

    func setAutoCpuEnabled(_ enabled: Bool, config: AutoCPUConfig = .standard) {
        autoCpuEnabled = enabled
        os_unfair_lock_lock(&lock)
        targetAutoCpuEnabled = enabled
        autoCpuConfig = config
        os_unfair_lock_unlock(&lock)
    }

    func setAutoShiftEnabled(_ enabled: Bool) {
        autoShiftEnabled = enabled
        os_unfair_lock_lock(&lock)
        targetAutoShiftEnabled = enabled
        os_unfair_lock_unlock(&lock)
    }

    static func gyroCornerLoad(rollDeg: Double, pitchDeg: Double) -> Double {
        let mag = max(0.0, hypot(rollDeg, pitchDeg) - 4.0)
        return min(1.0, mag / 35.0)
    }

    static func lateralBankBias(rollDeg: Double) -> Double {
        let deadband = 3.0
        guard abs(rollDeg) > deadband else { return 0.0 }
        let adjusted = rollDeg > 0 ? (rollDeg - deadband) : (rollDeg + deadband)
        return max(-1.0, min(1.0, adjusted / 30.0))
    }

    func updateSensorFrame(_ frame: SensorFrame) {
        let p = min(1.0, max(0.0, frame.maxPressure))
        let gLoad = Self.gyroCornerLoad(rollDeg: frame.rollDeg, pitchDeg: frame.pitchDeg)
        let bias = Self.lateralBankBias(rollDeg: frame.rollDeg)
        cpuLoadSource.updateLidAngle(frame.lidDeg)
        setBoostPressure(p)
        if abs(gyroLoad - gLoad) > 0.01 { gyroLoad = gLoad }
        if abs(gyroBankBias - bias) > 0.01 { gyroBankBias = bias }
        os_unfair_lock_lock(&lock)
        targetGyroLoad = gLoad
        targetGyroBankBias = bias
        os_unfair_lock_unlock(&lock)
    }

    func setBoostPressure(_ pressure: Double) {
        let clamped = min(1.0, max(0.0, pressure))
        if abs(boostPressure - clamped) > 0.005 {
            boostPressure = clamped
        }
        os_unfair_lock_lock(&lock)
        targetBoostPressure = clamped
        os_unfair_lock_unlock(&lock)
    }

    func toggleExternal() {
        let wasRunning = running && !activeLabel.hasPrefix("PRESET:")
        stopImmediatelyForModeSwitch()
        mtBridge.closeMotor()
        externalTrackpad.toggle()
        if wasRunning {
            startEngine()
        }
    }

    // MARK: - Sound Presets

    func playPreset(_ preset: SoundPreset) {
        guard ensureMotorOpen() else { return }

        let lease = arbiter.acquire(.preset)
        let label = "PRESET: \(preset.rawValue.uppercased())"

        os_unfair_lock_lock(&lock)
        activeLease = lease
        currentPresetLabel = label
        fsm.forceImmediateOff()
        os_unfair_lock_unlock(&lock)

        activeMode = .presets
        running = true
        activeLabel = label
        errorMessage = nil

        let thread = Thread { [weak self] in
            guard let self else { return }
            lease.beginWorker()
            defer { lease.endWorker() }
            pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)

            switch preset {
            case .valkyries: self.runValkyries(lease: lease)
            case .scifi: self.runSciFi(lease: lease)
            case .scifiLow: self.runSciFiLow(lease: lease)
            case .sweep: self.runSweep(lease: lease)
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if !lease.isRevoked && self.activeLabel == label {
                    self.running = false
                    self.activeLabel = "STANDBY"
                    self.liveRpm = 0
                }
            }
        }
        thread.qualityOfService = .userInteractive
        lease.bindWorkerThread(thread)
        thread.start()
    }

    // MARK: - Shutdown & Helpers

    private func stopImmediatelyForModeSwitch() {
        os_unfair_lock_lock(&lock)
        let lease = activeLease
        activeLease = nil
        currentPresetLabel = nil
        targetGas = 0.0
        blipBoost = 0.0
        fsm.forceImmediateOff()
        os_unfair_lock_unlock(&lock)

        arbiter.release(lease)

        running = false
        gas = 0.0
        liveRpm = 0
        liveGear = 1
        fsmState = .offManual
        liveHz = Int(idleHz.rounded())
        activeLabel = "STANDBY"
    }

    private func shutdownImmediately() {
        cpuLoadSource.stop()
        os_unfair_lock_lock(&lock)
        let lease = activeLease
        activeLease = nil
        fsm.forceImmediateOff()
        os_unfair_lock_unlock(&lock)
        arbiter.release(lease)
        mtBridge.closeMotor()
    }

    private func ensureMotorOpen() -> Bool {
        if mtBridge.openMotor(preferExternal: externalTrackpad) {
            errorMessage = nil
            return true
        }
        errorMessage = mtBridge.lastError ?? "Force Touch трекпад не знайдено."
        return false
    }

    private func handleCPUSample(_ snap: CPULoadSnapshot) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.cpuLoad = snap.smoothedLoad
            self.environmentMuted = snap.isMutedByEnvironment
        }
    }

    private func presetGainScale() -> Float {
        os_unfair_lock_lock(&lock)
        let m = targetMixerSettings.master
        let q = targetQuietProfile.masterScale
        os_unfair_lock_unlock(&lock)
        return Float(min(1.0, max(0.0, m * q)))
    }

    private func waitUntil(_ t: UInt64, lease: MotorLease) {
        let margin = UInt64(0.0015 * ticksPerSecond)
        while !lease.isRevoked && !Thread.current.isCancelled {
            let n = mach_absolute_time()
            if n >= t { return }
            if t - n > margin {
                usleep(useconds_t(Double(t - n - margin) / ticksPerSecond * 1e6))
            }
        }
    }

    private func pause(_ seconds: Double, lease: MotorLease) {
        let end = mach_absolute_time() + UInt64(seconds * ticksPerSecond)
        while mach_absolute_time() < end && !lease.isRevoked && !Thread.current.isCancelled {
            usleep(4000)
        }
    }

    // MARK: - Real-time Engine Audio Loop (Dual-Mode Synthesis)

    private func runEngineLoop(lease: MotorLease) {
        lease.beginWorker()
        defer { lease.endWorker() }
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)

        let startTicks = mach_absolute_time()
        var t = 0.0
        var lastUi = -1.0
        var abLoopClock = 0.0

        var crankDeg = 0.0
        var firingIdx = 0
        var bankLeftHeat = 0.0
        var bankRightHeat = 0.0

        while !lease.isRevoked && !Thread.current.isCancelled {
            let cpuSnap = cpuLoadSource.snapshot()

            os_unfair_lock_lock(&lock)
            let prof = targetProfile
            let baseIdleHz = targetIdleHz
            let manualGas = max(targetGas, blipBoost)
            blipBoost = max(0.0, blipBoost - 0.022)
            let curBoost = targetBoostPressure
            let curGyroLoad = targetGyroLoad
            let curBankBias = targetGyroBankBias
            let curQuiet = targetQuietProfile
            let curMixer = targetMixerSettings
            let curAutoCpu = targetAutoCpuEnabled
            let curAutoShift = targetAutoShiftEnabled
            let curAutoCfg = autoCpuConfig
            os_unfair_lock_unlock(&lock)

            // 2-second A/B loop phrase for hands-free mixer auditioning.
            let abGas: Double
            if curMixer.abLoopActive {
                let phase = abLoopClock.truncatingRemainder(dividingBy: 2.0) / 2.0
                if phase < 0.22 {
                    abGas = 0.05
                } else if phase < 0.68 {
                    abGas = 0.05 + ((phase - 0.22) / 0.46) * 0.83
                } else if phase < 0.82 {
                    abGas = 0.02
                } else {
                    abGas = 0.05
                }
            } else {
                abGas = 0.0
            }

            let effectiveGasCmd = max(manualGas, abGas)
            let lastStepDt = t > 0 ? max(0.010, min(0.050, (Double(mach_absolute_time() - startTicks) / ticksPerSecond) - t + 0.016)) : 0.016

            // Step deterministic EngineFSM.
            os_unfair_lock_lock(&lock)
            let fsmOut = fsm.step(
                dt: lastStepDt,
                input: EngineFSMInput(
                    profile: prof,
                    baseIdleHz: baseIdleHz,
                    gasCommand: effectiveGasCmd,
                    boostPressure: min(1.0, max(curBoost, curGyroLoad * 0.45)),
                    cpuLoad: cpuSnap.smoothedLoad,
                    autoCpuEnabled: curAutoCpu,
                    autoCpuConfig: curAutoCfg,
                    environmentMuted: cpuSnap.isMutedByEnvironment,
                    autoShiftEnabled: curAutoShift
                )
            )
            os_unfair_lock_unlock(&lock)

            // If stopping coast-down finished into manual OFF, exit cleanly.
            if fsmOut.state == .offManual {
                break
            }

            // If parked in Auto CPU mode, sleep cleanly while polling wakeup conditions.
            if fsmOut.state == .parkedAuto || !fsmOut.isPhysicallyActive {
                let sleepStep = 0.050
                os_unfair_lock_lock(&lock)
                telemetry = LiveTelemetry(
                    crankDeg: crankDeg,
                    firingIdx: -1,
                    rpm: 0,
                    hz: baseIdleHz,
                    gas: 0,
                    boostPressure: curBoost,
                    gear: fsmOut.gear,
                    fsmState: fsmOut.state,
                    cpuLoad: cpuSnap.smoothedLoad,
                    bankLeftHeat: bankLeftHeat * 0.9,
                    bankRightHeat: bankRightHeat * 0.9,
                    shiftFlash: false,
                    overrunPop: false,
                    firingPulseTime: mach_absolute_time()
                )
                os_unfair_lock_unlock(&lock)

                if t - lastUi >= 0.05 {
                    lastUi = t
                    DispatchQueue.main.async { [weak self] in
                        guard let self, !lease.isRevoked else { return }
                        self.liveRpm = 0
                        self.liveHz = Int(baseIdleHz.rounded())
                        self.liveGear = fsmOut.gear
                        self.fsmState = fsmOut.state
                        self.activeLabel = fsmOut.state == .parkedAuto ? "PARKED (CPU)" : "MUTED"
                    }
                }
                t += sleepStep
                abLoopClock += sleepStep
                waitUntil(startTicks + UInt64(t * ticksPerSecond), lease: lease)
                continue
            }

            let rpm = max(60.0, fsmOut.rpm)
            let smoothGas = fsmOut.smoothGas
            let camRoughness = max(prof.roughnessFloor, 1.0 - smoothGas * 0.85)
            let nCyl = max(1, prof.firingDeg.count)

            var stepDuration = 0.016
            var displayHz = baseIdleHz
            var pulseFired = false

            if fsmOut.state == .stopping {
                // Coast-down wind-down: compression shudders + hot-metal cooling ticks
                stepDuration = 0.028
                if let coolHz = fsmOut.coolingTickHz {
                    let coolInputs = [BandToneInput(band: .tick, hz: coolHz, weight: 0.75)]
                    let mixed = mixer.mix(
                        inputs: coolInputs,
                        settings: curMixer,
                        quietScale: curQuiet.masterScale,
                        envelope: 0.30
                    )
                    if !mixed.shouldSkip {
                        lease.play(mixed.tones, ms: 6.0, level: mixed.level)
                    }
                    displayHz = coolHz
                } else if fsmOut.shudderPulseTrigger {
                    let shudderHz = max(36.0, baseIdleHz * 0.78)
                    let shudderInputs = [
                        BandToneInput(band: .fundamental, hz: shudderHz, weight: 1.0),
                        BandToneInput(band: .h2, hz: shudderHz * 2.0, weight: 0.65),
                    ]
                    let mixed = mixer.mix(
                        inputs: shudderInputs,
                        settings: curMixer,
                        quietScale: curQuiet.masterScale,
                        envelope: 0.72
                    )
                    if !mixed.shouldSkip {
                        lease.play(mixed.tones, ms: 26.0, level: mixed.level)
                    }
                    displayHz = shudderHz
                    pulseFired = true
                } else if rpm > 55.0 {
                    let spinHz = max(32.0, baseIdleHz * prof.pitchScale * (rpm / max(480.0, baseIdleHz * 11.8)))
                    let spinInputs = [
                        BandToneInput(band: .fundamental, hz: spinHz, weight: 0.75),
                        BandToneInput(band: .h2, hz: spinHz * 1.95, weight: 0.35),
                    ]
                    let mixed = mixer.mix(
                        inputs: spinInputs,
                        settings: curMixer,
                        quietScale: curQuiet.masterScale,
                        envelope: fsmOut.envelopeGain * 0.45
                    )
                    if !mixed.shouldSkip {
                        lease.play(mixed.tones, ms: stepDuration * 1000.0 * 0.80, level: mixed.level)
                    }
                    crankDeg = (crankDeg + rpm * 6.0 * stepDuration).truncatingRemainder(dividingBy: 720.0)
                    displayHz = spinHz
                }
            } else if fsmOut.isStarterActive {
                // Realistic cranking cadence per engine family
                let crankPeriod = max(0.025, min(0.095, (720.0 / Double(nCyl)) / (6.0 * max(120.0, rpm))))
                stepDuration = crankPeriod
                let starterHz = max(48.0, baseIdleHz * prof.pitchScale * 0.78)
                let starterWhirHz = prof.id == "gallardo-1" || prof.id == "gallardo-2" || prof.id == "v12-60" || prof.id == "flat-v8"
                    ? 420.0
                    : 260.0
                let crankInputs = [
                    BandToneInput(band: .fundamental, hz: starterHz, weight: 0.85),
                    BandToneInput(band: .h2, hz: starterWhirHz, weight: 0.55),
                    BandToneInput(band: .tick, hz: starterWhirHz * 2.4, weight: 0.25),
                ]
                let mixed = mixer.mix(
                    inputs: crankInputs,
                    settings: curMixer,
                    quietScale: curQuiet.masterScale,
                    envelope: fsmOut.envelopeGain
                )
                if !mixed.shouldSkip {
                    lease.play(mixed.tones, ms: stepDuration * 1000.0 * 0.78, level: mixed.level)
                }
                crankDeg = (crankDeg + rpm * 6.0 * stepDuration).truncatingRemainder(dividingBy: 720.0)
                firingIdx = (firingIdx + 1) % nCyl
                displayHz = starterHz
                pulseFired = true
            } else if rpm < 1500.0 {
                // LOW-RPM SYNTHESIS (< 1500 RPM): pulse-per-firing, continuous crank integration
                let idx = firingIdx % nCyl
                let nextIdx = (idx + 1) % nCyl
                let curDeg = prof.firingDeg[idx]
                let nextDeg = nextIdx == 0 ? prof.firingDeg[0] + 720.0 : prof.firingDeg[nextIdx]
                let deltaDeg = max(12.0, nextDeg - curDeg)

                let ampScale = 1.0 - (1.0 - prof.lopeAmp[idx]) * camRoughness
                let timingScale = 1.0 + (prof.lopeTiming[idx] - 1.0) * camRoughness

                let rawPeriod = (deltaDeg / (6.0 * rpm)) * timingScale
                let pulsePeriod = max(0.011, min(0.088, rawPeriod))
                stepDuration = pulsePeriod

                let rpmNorm = min(1.0, rpm / max(1.0, prof.maxRpm))
                let baseToneHz = baseIdleHz * prof.pitchScale * (1.0 + 1.55 * smoothGas + 0.75 * rpmNorm)
                let asymFactor = 1.0 + (1.0 - deltaDeg / (720.0 / Double(nCyl))) * 0.18
                let f = min(3200.0, max(32.0, baseToneHz * asymFactor * Double.random(in: 0.98...1.02)))
                displayHz = f

                var inputs: [BandToneInput] = [
                    BandToneInput(band: .tick, hz: min(3400.0, f * 5.0), weight: 0.16 + 0.14 * smoothGas),
                    BandToneInput(band: .fundamental, hz: f, weight: 1.0 * ampScale),
                    BandToneInput(band: .h2, hz: min(3600.0, f * 1.98), weight: prof.h2),
                    BandToneInput(
                        band: .h3,
                        hz: min(3800.0, f * 3.03),
                        weight: (prof.h3Base + prof.h3Gas * smoothGas) * (1.0 + 0.45 * curBoost)
                    ),
                ]
                if prof.turboWhistle > 0 || curBoost > 0.15 {
                    let turboLevel = max(smoothGas, curBoost * 0.65)
                    if turboLevel > 0.10 {
                        inputs.append(
                            BandToneInput(
                                band: .turbo,
                                hz: min(3800.0, 820.0 + 1600.0 * max(smoothGas, curBoost)),
                                weight: (prof.turboWhistle + curBoost * 0.40) * turboLevel
                            )
                        )
                    }
                }
                if fsmOut.overrunPopTrigger && Double.random(in: 0...1) < 0.34 {
                    inputs.append(BandToneInput(band: .overrun, hz: min(3500.0, f * 4.4), weight: 0.60 + 0.40 * curBoost))
                }
                if fsmOut.ignitionPunchTrigger || fsmOut.shiftThumpTrigger {
                    inputs.append(BandToneInput(band: .fundamental, hz: max(42.0, f * 0.85), weight: 0.85))
                }

                let env = fsmOut.envelopeGain * (0.72 + 0.28 * smoothGas) * ampScale
                let mixed = mixer.mix(
                    inputs: inputs,
                    settings: curMixer,
                    quietScale: curQuiet.masterScale,
                    envelope: env
                )
                if !mixed.shouldSkip {
                    lease.play(mixed.tones, ms: pulsePeriod * 1000.0 * 0.84, level: mixed.level)
                }

                let crankStep = (pulsePeriod / max(0.001, rawPeriod)) * deltaDeg
                crankDeg = (curDeg + crankStep).truncatingRemainder(dividingBy: 720.0)
                firingIdx = nextIdx
                pulseFired = true
            } else {
                // HIGH-RPM SYNTHESIS (>= 1500 RPM): 10–25ms aggregated windows, integer-period packets,
                // clean harmonic pair folded inside the 660–1050 Hz trackpad sweet spot.
                let nominalWindow = 0.016
                let firingHz = (rpm / 60.0) * (Double(nCyl) / 2.0)
                let rawPrimaryHz = max(70.0, firingHz * prof.pitchScale * (1.0 + 0.18 * smoothGas))

                let sweetPrimary = resonanceMap.sweetSpotFold(rawPrimaryHz, minHz: 660.0, maxHz: 1050.0)
                let adjustedPrimary = resonanceMap.adjustFrequency(sweetPrimary, avoidDeadSpots: curMixer.avoidDeadSpots)
                let harmonicPairRaw = adjustedPrimary * 1.5
                let harmonicPair = resonanceMap.adjustFrequency(
                    harmonicPairRaw > 1976.0 ? adjustedPrimary * 1.25 : harmonicPairRaw,
                    avoidDeadSpots: curMixer.avoidDeadSpots
                )

                let packetSec: Double
                if curMixer.integerPeriodPackets {
                    let cycles = max(1.0, (nominalWindow * adjustedPrimary).rounded())
                    packetSec = max(0.010, min(0.025, cycles / adjustedPrimary))
                } else {
                    packetSec = nominalWindow
                }
                stepDuration = packetSec
                displayHz = adjustedPrimary

                let h3Hz = resonanceMap.adjustFrequency(
                    min(1976.0, adjustedPrimary * 2.0),
                    avoidDeadSpots: curMixer.avoidDeadSpots
                )
                var inputs: [BandToneInput] = [
                    BandToneInput(band: .tick, hz: min(2400.0, adjustedPrimary * 2.2), weight: 0.15 + 0.16 * smoothGas),
                    BandToneInput(band: .fundamental, hz: adjustedPrimary, weight: 1.0),
                    BandToneInput(band: .h2, hz: harmonicPair, weight: max(0.42, prof.h2)),
                    BandToneInput(
                        band: .h3,
                        hz: h3Hz,
                        weight: (prof.h3Base + prof.h3Gas * smoothGas) * (1.0 + 0.55 * curBoost)
                    ),
                ]
                if prof.turboWhistle > 0 || curBoost > 0.15 {
                    let turboWeight = (prof.turboWhistle + curBoost * 0.45) * max(smoothGas, curBoost * 0.7)
                    if turboWeight > 0.03 {
                        let turboHz = resonanceMap.adjustFrequency(
                            min(2350.0, 1245.0 + 720.0 * max(smoothGas, curBoost)),
                            avoidDeadSpots: curMixer.avoidDeadSpots
                        )
                        inputs.append(BandToneInput(band: .turbo, hz: turboHz, weight: turboWeight))
                    }
                }
                if fsmOut.overrunPopTrigger {
                    let popHz = resonanceMap.adjustFrequency(1480.0, avoidDeadSpots: curMixer.avoidDeadSpots)
                    inputs.append(BandToneInput(band: .overrun, hz: popHz, weight: 0.65 + 0.45 * curBoost))
                }
                if fsmOut.shiftThumpTrigger {
                    inputs.append(BandToneInput(band: .fundamental, hz: 74.0, weight: 0.90))
                }

                let env = fsmOut.envelopeGain * (0.78 + 0.22 * smoothGas)
                let mixed = mixer.mix(
                    inputs: inputs,
                    settings: curMixer,
                    quietScale: curQuiet.masterScale,
                    envelope: env
                )
                if !mixed.shouldSkip {
                    lease.play(mixed.tones, ms: packetSec * 1000.0, level: mixed.level)
                }

                let prevDeg = crankDeg
                crankDeg = (crankDeg + rpm * 6.0 * packetSec).truncatingRemainder(dividingBy: 720.0)
                let advCount = max(1, Int((rpm * 6.0 * packetSec / (720.0 / Double(nCyl))).rounded()))
                firingIdx = (firingIdx + advCount) % nCyl
                if crankDeg != prevDeg { pulseFired = true }
            }

            if pulseFired {
                let leftBias = 1.0 + max(0.0, -curBankBias) * 0.35 - max(0.0, curBankBias) * 0.20
                let rightBias = 1.0 + max(0.0, curBankBias) * 0.35 - max(0.0, -curBankBias) * 0.20
                if firingIdx % 2 == 0 {
                    bankLeftHeat = min(1.0, (bankLeftHeat * 0.85 + 0.35 + 0.45 * smoothGas) * leftBias)
                    bankRightHeat *= 0.92
                } else {
                    bankRightHeat = min(1.0, (bankRightHeat * 0.85 + 0.35 + 0.45 * smoothGas) * rightBias)
                    bankLeftHeat *= 0.92
                }
            } else {
                bankLeftHeat *= 0.94
                bankRightHeat *= 0.94
            }

            os_unfair_lock_lock(&lock)
            telemetry = LiveTelemetry(
                crankDeg: crankDeg,
                firingIdx: firingIdx,
                rpm: rpm,
                hz: displayHz,
                gas: smoothGas,
                boostPressure: curBoost,
                gear: fsmOut.gear,
                fsmState: fsmOut.state,
                cpuLoad: cpuSnap.smoothedLoad,
                bankLeftHeat: bankLeftHeat,
                bankRightHeat: bankRightHeat,
                shiftFlash: fsmOut.shiftFlash,
                overrunPop: fsmOut.overrunPopTrigger,
                firingPulseTime: mach_absolute_time()
            )
            os_unfair_lock_unlock(&lock)

            if t - lastUi >= 0.05 {
                lastUi = t
                let r = Int(rpm.rounded())
                let h = Int(displayHz.rounded())
                let g = fsmOut.gear
                let st = fsmOut.state
                let label = st == .stopping ? "STOPPING" : prof.shortName.uppercased()
                DispatchQueue.main.async { [weak self] in
                    guard let self, !lease.isRevoked else { return }
                    self.liveRpm = r
                    self.liveHz = h
                    self.liveGear = g
                    self.fsmState = st
                    self.activeLabel = label
                }
            }

            t += stepDuration
            abLoopClock += stepDuration
            waitUntil(startTicks + UInt64(t * ticksPerSecond), lease: lease)
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !lease.isRevoked && !self.activeLabel.hasPrefix("PRESET:") {
                self.running = false
                self.liveRpm = 0
                self.liveGear = 1
                self.fsmState = self.fsm.state
                self.activeLabel = "STANDBY"
            }
        }
    }

    // MARK: - Sound Presets

    private func hz(_ note: String) -> Double {
        let names: [String: Int] = [
            "C": -9, "C#": -8, "D": -7, "D#": -6, "E": -5, "F": -4,
            "F#": -3, "G": -2, "G#": -1, "A": 0, "A#": 1, "B": 2,
        ]
        guard let last = note.last, let oct = Int(String(last)), let semi = names[String(note.dropLast())] else { return 440 }
        return 440 * pow(2, Double(semi + (oct - 4) * 12) / 12)
    }

    private func runValkyries(lease: MotorLease) {
        let eighth = 0.21
        let notes: [(String, Double)] = [
            ("F#5", 0.5), ("B5", 1.5), ("F#5", 0.5), ("B5", 1.0), ("D6", 3.0), ("B5", 2.5),
            ("B5", 0.5), ("D6", 1.5), ("B5", 0.5), ("D6", 1.0), ("F#6", 3.0), ("D6", 2.5),
            ("D6", 0.5), ("F#6", 1.5), ("D6", 0.5), ("F#6", 1.0), ("A6", 3.0), ("D6", 2.5),
            ("D6", 0.5), ("G6", 1.5), ("D6", 0.5), ("G6", 1.0), ("B6", 2.5), ("F#6", 0.5),
            ("D6", 1.5), ("B5", 0.5), ("D6", 1.0), ("F#6", 2.5),
            ("F#5", 0.5), ("B5", 1.5), ("F#5", 0.5), ("B5", 1.0), ("D6", 3.0), ("B5", 2.5),
            ("B5", 0.5), ("D6", 1.5), ("B5", 0.5), ("D6", 1.0), ("F#6", 3.0), ("D6", 2.5),
            ("D6", 0.5), ("F#6", 1.5), ("D6", 0.5), ("F#6", 1.0), ("A6", 3.0), ("F#6", 2.0), ("B5", 4.0),
        ]
        let start = mach_absolute_time()
        var t = 0.0, at = 0.0
        for (i, (name, eighths)) in notes.enumerated() where !lease.isRevoked {
            let f = hz(name)
            let length = eighths * eighth
            let sounding = max(0.02, length - min(0.028, length * 0.16))
            while t < at + sounding && !lease.isRevoked {
                let age = t - at
                var level = age < 0.01 ? 0.75 + 0.25 * age / 0.01 : 1.0
                if i == notes.count - 1 { level *= max(0, 1 - age / length) }
                let seg = max(1, (0.04 * f).rounded()) / f
                let scale = presetGainScale()
                lease.play([(f, 1)], ms: min(seg, at + sounding - t + 0.004) * 1000, level: Float(level) * scale)
                t += seg
                waitUntil(start + UInt64(t * ticksPerSecond), lease: lease)
            }
            at += length
            if t < at {
                t = at
                waitUntil(start + UInt64(t * ticksPerSecond), lease: lease)
            }
        }
    }

    private func runSciFi(lease: MotorLease) {
        func chirp(_ f0: Double, _ f1: Double, dur: Double, harmonic: Double = 0, level: Float = 1.0) {
            let start = mach_absolute_time()
            var t = 0.0
            let step = 0.014
            while t < dur && !lease.isRevoked {
                let u = t / dur
                let f = f0 * pow(f1 / f0, u)
                let env = Float(min(1, u * 8) * (1 - pow(u, 2.2) * 0.35))
                var tones: [(Double, Double)] = [(f, 1.0)]
                if harmonic > 0 { tones.append((f * harmonic, 0.45)) }
                lease.play(tones, ms: step * 1000 * 1.15, level: level * env * presetGainScale())
                t += step
                waitUntil(start + UInt64(t * ticksPerSecond), lease: lease)
            }
        }
        func beep(_ hz1: Double, _ hz2: Double? = nil, dur: Double, level: Float = 1.0) {
            var tones: [(Double, Double)] = [(hz1, 1.0)]
            if let hz2 { tones.append((hz2, 0.55)) }
            let start = mach_absolute_time()
            var t = 0.0
            while t < dur && !lease.isRevoked {
                let chunk = min(0.035, dur - t)
                lease.play(tones, ms: max(12, chunk * 1000 * 1.1), level: level * Float(1.0 - 0.3 * (t / dur)) * presetGainScale())
                t += max(0.012, chunk)
                waitUntil(start + UInt64(t * ticksPerSecond), lease: lease)
            }
        }

        for f in [660.0, 880.0, 1320.0, 1760.0] where !lease.isRevoked {
            beep(f, f * 1.5, dur: 0.085)
            pause(0.025, lease: lease)
        }
        pause(0.22, lease: lease)
        let pool = [784.0, 932.0, 1046.0, 1175.0, 1397.0, 1568.0, 1865.0, 2093.0, 2349.0]
        for i in 0..<24 where !lease.isRevoked {
            let f = pool[(i * 7 + (i % 3) * 5) % pool.count]
            beep(f, (i % 4 == 0) ? f * 1.25 : nil, dur: i % 5 == 0 ? 0.065 : 0.032)
            pause(i % 6 == 0 ? 0.05 : 0.015, lease: lease)
        }
        pause(0.22, lease: lease)
        chirp(900, 2400, dur: 0.22, harmonic: 1.5)
        for i in 0..<16 where !lease.isRevoked {
            beep(i % 2 == 0 ? 1200 : 2150, dur: 0.028)
            pause(0.008, lease: lease)
        }
        chirp(2200, 1100, dur: 0.16)
        pause(0.22, lease: lease)
        chirp(160, 2700, dur: 1.0, harmonic: 1.5)
        pause(0.05, lease: lease)
        beep(1047, 1568, dur: 0.12)
        pause(0.03, lease: lease)
        beep(1568, 2093, dur: 0.22)
    }

    private func runSciFiLow(lease: MotorLease) {
        func crunch(_ f0: Double, _ f1: Double, dur: Double) {
            let start = mach_absolute_time()
            var t = 0.0
            let step = 0.016
            while t < dur && !lease.isRevoked {
                let f = f0 * pow(f1 / f0, t / dur)
                lease.play([(f, 1.0), (f * 1.37, 0.7)], ms: step * 1000 * 1.1, level: presetGainScale())
                t += step
                waitUntil(start + UInt64(t * ticksPerSecond), lease: lease)
            }
        }
        crunch(65, 145, dur: 0.45)
        pause(0.18, lease: lease)
        let seeks = [72.0, 98.0, 115.0, 84.0, 138.0, 68.0, 165.0, 92.0]
        for b in 0..<4 where !lease.isRevoked {
            for i in 0..<5 where !lease.isRevoked {
                let f = seeks[(b * 5 + i * 3) % seeks.count]
                lease.play([(f, 1.0), (f * 1.49, 0.65)], ms: 20, level: presetGainScale())
                pause(i % 3 == 0 ? 0.045 : 0.025, lease: lease)
            }
            pause(0.14, lease: lease)
        }
        crunch(190, 58, dur: 0.75)
    }

    private func runSweep(lease: MotorLease) {
        let start = mach_absolute_time()
        var t = 0.0
        let seconds = 5.0
        while t < seconds && !lease.isRevoked {
            let f = 100 * pow(40, t / seconds)
            let seg = max(1, (0.02 * f).rounded()) / f
            lease.play([(f, 1)], ms: seg * 1000, level: presetGainScale())
            t += seg
            waitUntil(start + UInt64(t * ticksPerSecond), lease: lease)
        }
    }
}
