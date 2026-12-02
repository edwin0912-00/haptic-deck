import Foundation

// MARK: - Deterministic Engine State Machine, Gearbox & Start/Stop Animations

struct AutoCPUConfig: Equatable {
    var parkThreshold: Double = 0.04
    var parkHoldSeconds: Double = 60.0
    var wakeThreshold: Double = 0.10
    var wakeHoldSeconds: Double = 1.5

    static let standard = AutoCPUConfig()
    static let demoFast = AutoCPUConfig(
        parkThreshold: 0.04,
        parkHoldSeconds: 6.0,
        wakeThreshold: 0.10,
        wakeHoldSeconds: 0.8
    )
}

struct EngineStartStopTuning {
    let crankingDuration: Double
    let crankRpm: Double
    let crankWobble: Double
    let ignitionPunchDuration: Double
    let catchPeakRpm: Double
    let catchDuration: Double
    let warmUpDuration: Double
    let stopDuration: Double
    let shudderPulseCount: Int

    static func forProfile(_ profile: EngineProfile) -> EngineStartStopTuning {
        switch profile.id {
        case "muscle-v8", "viper-v10":
            return EngineStartStopTuning(
                crankingDuration: 0.92,
                crankRpm: 175,
                crankWobble: 0.34,
                ignitionPunchDuration: 0.070,
                catchPeakRpm: 2150,
                catchDuration: 0.36,
                warmUpDuration: 1.10,
                stopDuration: 1.25,
                shudderPulseCount: 4
            )
        case "gallardo-1", "gallardo-2", "v12-60", "flat-v8", "audi-a8-w12":
            return EngineStartStopTuning(
                crankingDuration: 0.56,
                crankRpm: 330,
                crankWobble: 0.10,
                ignitionPunchDuration: 0.045,
                catchPeakRpm: 2800,
                catchDuration: 0.32,
                warmUpDuration: 0.90,
                stopDuration: 0.85,
                shudderPulseCount: 2
            )
        case "bmw-b48", "bmw-i6", "audi-i5", "audi-a8-v8", "audi-s8-v10", "vw-vr5", "vw-w8":
            return EngineStartStopTuning(
                crankingDuration: 0.64,
                crankRpm: 260,
                crankWobble: 0.14,
                ignitionPunchDuration: 0.050,
                catchPeakRpm: 1950,
                catchDuration: 0.30,
                warmUpDuration: 0.95,
                stopDuration: 0.95,
                shudderPulseCount: 2
            )
        case "rotary-13b":
            return EngineStartStopTuning(
                crankingDuration: 0.84,
                crankRpm: 240,
                crankWobble: 0.42,
                ignitionPunchDuration: 0.055,
                catchPeakRpm: 2650,
                catchDuration: 0.35,
                warmUpDuration: 1.05,
                stopDuration: 1.05,
                shudderPulseCount: 3
            )
        default:
            return EngineStartStopTuning(
                crankingDuration: 0.74,
                crankRpm: 225,
                crankWobble: 0.22,
                ignitionPunchDuration: 0.055,
                catchPeakRpm: 2100,
                catchDuration: 0.32,
                warmUpDuration: 1.00,
                stopDuration: 1.05,
                shudderPulseCount: 3
            )
        }
    }
}

struct EngineFSMInput {
    var profile: EngineProfile
    var baseIdleHz: Double
    var gasCommand: Double
    var boostPressure: Double = 0.0
    var cpuLoad: Double = 0.0
    var autoCpuEnabled: Bool = false
    var autoCpuConfig: AutoCPUConfig = .standard
    var environmentMuted: Bool = false
    var autoShiftEnabled: Bool = true
}

struct EngineFSMOutput {
    var state: EngineFSMState
    var rpm: Double
    var smoothGas: Double
    var gear: Int
    var isPhysicallyActive: Bool
    var isStarterActive: Bool
    var isFuelCut: Bool
    var envelopeGain: Double
    var shiftFlash: Bool
    var shiftThumpTrigger: Bool
    var ignitionPunchTrigger: Bool
    var shudderPulseTrigger: Bool
    var coolingTickHz: Double?
    var overrunPopTrigger: Bool
    var limiterBounceActive: Bool
}

final class EngineFSM {
    static let gearRatios: [Double] = [3.4, 2.25, 1.58, 1.22, 0.98, 0.82]

    private(set) var state: EngineFSMState = .offManual
    private(set) var rpm: Double = 0.0
    private(set) var smoothGas: Double = 0.0
    private(set) var gear: Int = 1

    private var stateElapsed: Double = 0.0
    private var stopTargetState: EngineFSMState = .offManual
    private var stopStartRpm: Double = 0.0
    private var stopWarmth: Double = 0.0
    private var emittedShudders: Int = 0
    private var emittedCoolingTicks: Int = 0
    private var nextCoolingTickAt: Double = 0.0

    private var lowCpuAccum: Double = 0.0
    private var highCpuAccum: Double = 0.0

    private var shiftCutRemaining: Double = 0.0
    private var shiftFlashRemaining: Double = 0.0
    private var shiftCooldownRemaining: Double = 0.0
    private var limiterCutRemaining: Double = 0.0
    private var overrunRemaining: Double = 0.0
    private var prevGasCommand: Double = 0.0

    private var pendingIgnitionPunch: Bool = false
    private var pendingShiftThump: Bool = false
    private var lastIdleRpm: Double = 640.0

    func startEngine(initialGas: Double = 0.0) {
        let clampedGas = min(1.0, max(0.0, initialGas))
        smoothGas = max(smoothGas, clampedGas * 0.25)
        lowCpuAccum = 0
        highCpuAccum = 0
        emittedShudders = 0
        emittedCoolingTicks = 0
        shiftCutRemaining = 0
        limiterCutRemaining = 0
        overrunRemaining = 0

        if state == .offManual || state == .parkedAuto || state == .stopping {
            gear = 1
            transition(to: .cranking)
        }
    }

    func stopEngine(parkedAuto: Bool = false) {
        stopTargetState = parkedAuto ? .parkedAuto : .offManual
        if state == .offManual || state == .parkedAuto {
            state = stopTargetState
            rpm = 0
            smoothGas = 0
            return
        }
        if state == .stopping {
            return
        }
        stopStartRpm = max(rpm, 420.0)
        stopWarmth = max(stopWarmth, min(1.0, (rpm / 3200.0) * 0.7 + smoothGas * 0.5 + 0.15))
        emittedShudders = 0
        emittedCoolingTicks = 0
        nextCoolingTickAt = 0.0
        shiftCutRemaining = 0
        limiterCutRemaining = 0
        transition(to: .stopping)
    }

    func forceImmediateOff() {
        state = .offManual
        stateElapsed = 0
        rpm = 0
        smoothGas = 0
        gear = 1
        shiftCutRemaining = 0
        limiterCutRemaining = 0
        overrunRemaining = 0
    }

    @discardableResult
    func shiftUp(profile: EngineProfile, boostPressure: Double = 0.0) -> Bool {
        guard state.isRunningPhase, gear < Self.gearRatios.count else { return false }
        applyGearChange(to: gear + 1, profile: profile, boostPressure: boostPressure)
        return true
    }

    @discardableResult
    func shiftDown(profile: EngineProfile, boostPressure: Double = 0.0) -> Bool {
        guard state.isRunningPhase, gear > 1 else { return false }
        applyGearChange(to: gear - 1, profile: profile, boostPressure: boostPressure)
        return true
    }

    func step(dt rawDt: Double, input: EngineFSMInput) -> EngineFSMOutput {
        let dt = min(0.05, max(0.001, rawDt))
        let tuning = EngineStartStopTuning.forProfile(input.profile)
        let idleRpm = max(480.0, min(1450.0, input.baseIdleHz * 11.8))
        lastIdleRpm = idleRpm

        let clampedGas = min(1.0, max(0.0, input.gasCommand))
        let boost = min(1.0, max(0.0, input.boostPressure))
        let effectiveMaxRpm = input.profile.maxRpm + boost * 400.0

        // Auto CPU wake / sleep hysteresis (`offManual` never auto-starts).
        if input.autoCpuEnabled {
            updateAutoCPUHysteresis(dt: dt, input: input)
        } else {
            lowCpuAccum = 0
            highCpuAccum = 0
        }

        // Smooth throttle + lift-off overrun detection.
        let gasRate = clampedGas > smoothGas ? (1.0 - exp(-dt * 10.5)) : (1.0 - exp(-dt * 3.8))
        smoothGas += (clampedGas - smoothGas) * gasRate
        if prevGasCommand > 0.35 && clampedGas < 0.15 && state.isRunningPhase {
            overrunRemaining = 0.45
        }
        prevGasCommand = clampedGas

        if shiftFlashRemaining > 0 { shiftFlashRemaining = max(0, shiftFlashRemaining - dt) }
        if shiftCooldownRemaining > 0 { shiftCooldownRemaining = max(0, shiftCooldownRemaining - dt) }
        if overrunRemaining > 0 { overrunRemaining = max(0, overrunRemaining - dt) }

        stateElapsed += dt

        var isFuelCut = false
        var isStarterActive = false
        var envelopeGain = 1.0
        let ignitionTrigger = pendingIgnitionPunch
        pendingIgnitionPunch = false
        let shiftThumpTrigger = pendingShiftThump
        pendingShiftThump = false
        var shudderTrigger = false
        var coolingTickHz: Double? = nil
        var overrunTrigger = false
        var limiterActive = false

        switch state {
        case .offManual, .parkedAuto:
            rpm = 0
            envelopeGain = 0

        case .cranking:
            isStarterActive = true
            let u = min(1.0, stateElapsed / max(0.15, tuning.crankingDuration))
            // Starter cadence dips slightly on each compression stroke
            let compressionMod = 1.0 - tuning.crankWobble * 0.5 * (1.0 + sin(stateElapsed * 16.0))
            rpm = tuning.crankRpm * (0.78 + 0.28 * u) * compressionMod
            envelopeGain = 0.58 + 0.24 * compressionMod
            if stateElapsed >= tuning.crankingDuration {
                pendingIgnitionPunch = true
                transition(to: .ignition)
            }

        case .ignition:
            let u = min(1.0, stateElapsed / max(0.02, tuning.ignitionPunchDuration))
            rpm = max(rpm, tuning.crankRpm * 1.45) + (idleRpm - tuning.crankRpm) * u * 0.7
            envelopeGain = 1.0
            if stateElapsed >= tuning.ignitionPunchDuration {
                transition(to: .catchRev)
            }

        case .catchRev:
            let u = min(1.0, stateElapsed / max(0.08, tuning.catchDuration))
            let peak = max(tuning.catchPeakRpm, idleRpm + (effectiveMaxRpm - idleRpm) * clampedGas * 0.72)
            let curve = sin(min(1.0, u) * .pi * 0.5)
            rpm = rpm + (peak - rpm) * min(1.0, curve * 0.45 + 0.22)
            envelopeGain = 0.94
            if stateElapsed >= tuning.catchDuration {
                transition(to: .warmUp)
            }

        case .warmUp:
            let u = min(1.0, stateElapsed / max(0.2, tuning.warmUpDuration))
            let settleTarget = idleRpm + (effectiveMaxRpm - idleRpm) * pow(smoothGas, 0.92)
            let warmIdleBoost = (1.0 - u) * 260.0
            let target = settleTarget + warmIdleBoost
            rpm += (target - rpm) * (1.0 - exp(-dt * 4.2))
            envelopeGain = 0.85 + 0.15 * smoothGas
            if stateElapsed >= tuning.warmUpDuration || clampedGas > 0.25 {
                transition(to: classifyRunningState(gas: smoothGas, cpuLoad: input.cpuLoad))
            }

        case .runningIdle, .runningLight, .runningCruise, .runningPull:
            state = classifyRunningState(gas: smoothGas, cpuLoad: input.cpuLoad)
            stopWarmth = min(1.0, max(stopWarmth * (1.0 - dt * 0.04), (rpm / effectiveMaxRpm) * 0.85 + smoothGas * 0.35))

            // Compute desired RPM in current gear with load/gas + gear ratio elasticity.
            let ratio = Self.gearRatios[gear - 1]
            let ratioLoad = 1.0 - (Self.gearRatios.first! - ratio) / (Self.gearRatios.first! - Self.gearRatios.last!) * 0.04
            let effectiveDrive = min(1.0, max(smoothGas, input.autoCpuEnabled ? input.cpuLoad * 0.9 : 0.0))
            let targetRpm = idleRpm + (effectiveMaxRpm - idleRpm) * pow(effectiveDrive, 0.90) * ratioLoad

            if shiftCutRemaining > 0 {
                shiftCutRemaining = max(0, shiftCutRemaining - dt)
                isFuelCut = true
                envelopeGain = 0.20
                rpm += (targetRpm - rpm) * (1.0 - exp(-dt * 11.0))
                if boost > 0.25 && overrunRemaining <= 0 {
                    overrunTrigger = true
                    overrunRemaining = 0.10
                }
            } else {
                let inertiaRate = targetRpm > rpm ? 7.5 : 4.2
                rpm += (targetRpm - rpm) * (1.0 - exp(-dt * inertiaRate))
            }

            // Rev-limiter bounce near ceiling.
            if rpm >= effectiveMaxRpm * 0.985 && smoothGas > 0.72 {
                if limiterCutRemaining <= 0 {
                    limiterCutRemaining = 0.055
                }
            }
            if limiterCutRemaining > 0 {
                limiterCutRemaining = max(0, limiterCutRemaining - dt)
                isFuelCut = true
                limiterActive = true
                rpm = max(idleRpm, rpm - effectiveMaxRpm * 0.045 * (dt / 0.055))
                envelopeGain = 0.28
            }

            // Automatic 6-speed gearbox hysteresis.
            if input.autoShiftEnabled && shiftCooldownRemaining <= 0 && shiftCutRemaining <= 0 {
                let scale = input.profile.maxRpm / 6000.0
                let baseUp = 3400.0 * scale
                let baseDown = max(idleRpm * 1.28, 1800.0 * scale)
                let dynamicUp = min(effectiveMaxRpm * 0.91, baseUp + (effectiveMaxRpm * 0.88 - baseUp) * smoothGas)
                if gear < Self.gearRatios.count && rpm >= dynamicUp && smoothGas > 0.22 {
                    applyGearChange(to: gear + 1, profile: input.profile, boostPressure: boost)
                } else if gear > 1 && rpm <= baseDown && smoothGas < 0.45 {
                    applyGearChange(to: gear - 1, profile: input.profile, boostPressure: boost)
                }
            }

            if overrunRemaining > 0 && !isFuelCut {
                overrunTrigger = true
            }

        case .stopping:
            isFuelCut = true
            let u = min(1.0, stateElapsed / max(0.35, tuning.stopDuration))
            // Flywheel inertia decay down to 0
            let decay = pow(max(0.0, 1.0 - u), 1.65)
            rpm = stopStartRpm * decay

            // 2-4 uneven compression shudder pulses between ~300 and ~80 RPM
            if rpm <= 320 && rpm >= 65 && emittedShudders < tuning.shudderPulseCount {
                let stepBand = (320.0 - 65.0) / Double(max(1, tuning.shudderPulseCount))
                let threshold = 320.0 - Double(emittedShudders) * stepBand
                if rpm <= threshold {
                    emittedShudders += 1
                    shudderTrigger = true
                }
            }

            envelopeGain = max(0.18, decay * 0.85)

            // After crank stops spinning, emit 3-5 faint hot-metal cooling ticks if engine was warm
            if u >= 0.72 {
                let maxTicks = stopWarmth > 0.12 ? 4 : 0
                if emittedCoolingTicks < maxTicks && stateElapsed >= nextCoolingTickAt {
                    emittedCoolingTicks += 1
                    nextCoolingTickAt = stateElapsed + 0.11 + Double(emittedCoolingTicks) * 0.03
                    coolingTickHz = 1650.0 + Double((emittedCoolingTicks * 137) % 520) // 1650...2170 Hz
                }
                if stateElapsed >= tuning.stopDuration && emittedCoolingTicks >= maxTicks {
                    rpm = 0
                    smoothGas = 0
                    gear = 1
                    state = stopTargetState
                    stateElapsed = 0
                }
            }
        }

        let physicallyActive = !input.environmentMuted
            && state != .offManual
            && state != .parkedAuto

        return EngineFSMOutput(
            state: state,
            rpm: rpm,
            smoothGas: smoothGas,
            gear: gear,
            isPhysicallyActive: physicallyActive,
            isStarterActive: isStarterActive,
            isFuelCut: isFuelCut,
            envelopeGain: envelopeGain,
            shiftFlash: shiftFlashRemaining > 0,
            shiftThumpTrigger: shiftThumpTrigger,
            ignitionPunchTrigger: ignitionTrigger,
            shudderPulseTrigger: shudderTrigger,
            coolingTickHz: coolingTickHz,
            overrunPopTrigger: overrunTrigger,
            limiterBounceActive: limiterActive
        )
    }

    // MARK: - Helpers

    private func transition(to next: EngineFSMState) {
        state = next
        stateElapsed = 0.0
    }

    private func classifyRunningState(gas: Double, cpuLoad: Double) -> EngineFSMState {
        let activity = max(gas, cpuLoad)
        if activity >= 0.65 { return .runningPull }
        if activity >= 0.30 { return .runningCruise }
        if activity >= 0.08 { return .runningLight }
        return .runningIdle
    }

    private func applyGearChange(to newGear: Int, profile: EngineProfile, boostPressure: Double) {
        let clampedGear = min(Self.gearRatios.count, max(1, newGear))
        guard clampedGear != gear else { return }
        let oldRatio = Self.gearRatios[gear - 1]
        let newRatio = Self.gearRatios[clampedGear - 1]
        gear = clampedGear

        let idleRpm = max(480.0, lastIdleRpm)
        let ratioScaledRpm = rpm * (newRatio / oldRatio)
        rpm = min(profile.maxRpm + boostPressure * 400.0, max(idleRpm, ratioScaledRpm))

        shiftCutRemaining = 0.085 // 85 ms shift torque cut (within 70–100ms canon)
        shiftFlashRemaining = 0.20
        shiftCooldownRemaining = 0.32
        pendingShiftThump = true
        if newRatio > oldRatio || boostPressure > 0.35 {
            overrunRemaining = max(overrunRemaining, 0.22)
        }
    }

    private func updateAutoCPUHysteresis(dt: Double, input: EngineFSMInput) {
        let cfg = input.autoCpuConfig
        if state == .offManual {
            return // Never auto-start from manual OFF.
        }
        if input.environmentMuted {
            if state.isRunningPhase || state == .cranking || state == .ignition || state == .catchRev || state == .warmUp {
                stopEngine(parkedAuto: true)
            }
            return
        }
        if state == .parkedAuto {
            lowCpuAccum = 0
            if input.cpuLoad > cfg.wakeThreshold {
                highCpuAccum += dt
                if highCpuAccum >= cfg.wakeHoldSeconds {
                    highCpuAccum = 0
                    startEngine(initialGas: min(0.45, input.cpuLoad))
                }
            } else {
                highCpuAccum = 0
            }
        } else if state.isRunningPhase {
            highCpuAccum = 0
            if input.cpuLoad < cfg.parkThreshold && input.gasCommand < 0.02 {
                lowCpuAccum += dt
                if lowCpuAccum >= cfg.parkHoldSeconds {
                    lowCpuAccum = 0
                    stopEngine(parkedAuto: true)
                }
            } else {
                lowCpuAccum = 0
            }
        }
    }
}

private extension EngineFSMState {
    var isRunningPhase: Bool {
        switch self {
        case .runningIdle, .runningLight, .runningCruise, .runningPull:
            return true
        default:
            return false
        }
    }
}
