import Foundation

func check(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \(msg)\n", stderr)
        exit(1)
    }
}

@main
enum HapticDeckTestRunner {
    static func main() {
        // 1. LayerMixer non-boosting budget check
        let mixer = LayerMixer()
        var s = MixerSettings()
        let allInputs: [BandToneInput] = [
            BandToneInput(band: .fundamental, hz: 784, weight: 1.0),
            BandToneInput(band: .h2, hz: 988, weight: 0.7),
        ]
        let fullMix = mixer.mix(inputs: allInputs, settings: s, quietScale: 1.0, envelope: 1.0)
        check(!fullMix.shouldSkip, "Full mix must produce output")

        s.bands[.h2]?.muted = true
        let mutedH2Mix = mixer.mix(inputs: allInputs, settings: s, quietScale: 1.0, envelope: 1.0)
        check(!mutedH2Mix.shouldSkip, "Muted H2 mix must still output fundamental")
        check(mutedH2Mix.level <= fullMix.level + 0.0001, "Muting H2 must NOT boost fundamental overall level")
        check(mutedH2Mix.tones.count == 1 && abs(mutedH2Mix.tones[0].amp - 1.0) < 1e-6, "Normalized tone weights must sum to 1.0")

        s.bands[.fundamental]?.muted = true
        let zeroMix = mixer.mix(inputs: allInputs, settings: s, quietScale: 1.0, envelope: 1.0)
        check(zeroMix.shouldSkip, "All bands muted must return shouldSkip")

        // 2. MotorArbiter single-owner check
        let arbiter = MotorArbiter.shared
        let l1 = arbiter.acquire(.engine)
        let l2 = arbiter.acquire(.companion)
        check(l1.isRevoked, "First lease must be revoked when companion acquires")
        check(!l2.isRevoked, "Second lease must be active")
        arbiter.release(l2)

        // 3. EngineFSM start/stop animations + Auto CPU + OffManual preservation
        let fsm = EngineFSM()
        fsm.startEngine(initialGas: 0.0)
        check(fsm.state == .cranking, "Start must enter cranking, not abrupt running")
        var reachedCatch = false
        for _ in 1...40 {
            let out = fsm.step(
                dt: 0.05,
                input: EngineFSMInput(
                    profile: allEngines[0],
                    baseIdleHz: 54,
                    gasCommand: 0.0,
                    boostPressure: 0.0,
                    cpuLoad: 0.05,
                    autoCpuEnabled: false,
                    environmentMuted: false,
                    autoShiftEnabled: true
                )
            )
            if out.state == .catchRev || out.state == .warmUp { reachedCatch = true }
        }
        check(reachedCatch, "Cranking must progress through Ignition/CatchRev/WarmUp")

        fsm.stopEngine(parkedAuto: false)
        check(fsm.state == .stopping, "Stop must enter stopping coast-down animation")
        var afterStop = fsm.step(
            dt: 0.05,
            input: EngineFSMInput(
                profile: allEngines[0],
                baseIdleHz: 54,
                gasCommand: 0.0,
                boostPressure: 0.0,
                cpuLoad: 0.85,
                autoCpuEnabled: true,
                environmentMuted: false,
                autoShiftEnabled: true
            )
        )
        for _ in 0..<40 {
            afterStop = fsm.step(
                dt: 0.05,
                input: EngineFSMInput(
                    profile: allEngines[0],
                    baseIdleHz: 54,
                    gasCommand: 0.0,
                    boostPressure: 0.0,
                    cpuLoad: 0.85,
                    autoCpuEnabled: true,
                    environmentMuted: false,
                    autoShiftEnabled: true
                )
            )
        }
        check(afterStop.state == .offManual, "Manual stop must stay OffManual even when CPU load is 85%")

        // 4. Pedal-from-standby gas preservation
        let ctrl = HapticDeckController()
        ctrl.setGas(1.0)
        check(ctrl.gas == 1.0, "Pre-start gas must be preserved")

        // 5. LidAngle kinematics
        let lid = LidAngleSensor()
        _ = lid.processSample(angleDeg: 95.0, timestamp: 1.0)
        let moving = lid.processSample(angleDeg: 105.0, timestamp: 1.1)
        check(moving.springGas > 0.05, "Lid motion must generate spring-return gas")
        let settled = lid.processSample(angleDeg: 105.0, timestamp: 1.35)
        check(settled.springGas == 0.0, "Lid stationary >150ms must return spring gas to 0")

        // 6. Companion EVE & WALL-E frequency bounds + Force Touch reaction
        let mood = CompanionMood()
        for st: EveState in [.wake, .scan, .curious, .surprised, .giggle, .purr, .callWalle, .intro, .directive, .dormant, .plasmaCannon] {
            let utt = EveVoice.utterance(for: st, maxPressure: 0.8, feltOnly: false, mood: mood)
            for seg in utt.segments {
                let f1 = seg.f1.value(at: 0.5, elapsed: 0.1)
                if case .silence = seg.timbre { continue }
                check(f1 >= 490 && f1 <= 2200, "EVE f1 out of bounds: \(f1)")
            }
        }
        check(EveVoice.pressureShiftedState(from: .purr, maxPressure: 0.82) == .plasmaCannon, "High Force Touch pressure must shift EVE reaction")

        // 7. Gyroscope corner load & lateral bank bias invariants
        check(HapticDeckController.gyroCornerLoad(rollDeg: 1.5, pitchDeg: -1.0) == 0.0, "Flat desk within 4° deadband must have zero gyro corner load")
        check(HapticDeckController.gyroCornerLoad(rollDeg: 39.0, pitchDeg: 0.0) == 1.0, "Steep 39° tilt must clamp gyro corner load to 1.0")
        check(HapticDeckController.lateralBankBias(rollDeg: 2.0) == 0.0, "Tiny tilt within 3° deadband must have zero lateral bias")
        check(HapticDeckController.lateralBankBias(rollDeg: -33.0) == -1.0 && HapticDeckController.lateralBankBias(rollDeg: 33.0) == 1.0, "Lateral bank bias must stay bounded in [-1, 1]")

        // 8. Living Desk Mode & Knock Rhythm Duel (CANON-HD-01 §5.1)
        let rec = SensorRecognizers()
        rec.recordKnockPulse(side: .left, at: 1.00, lidVel: 0.0)
        rec.recordKnockPulse(side: .left, at: 1.18, lidVel: 0.0)
        rec.recordKnockPulse(side: .left, at: 1.40, lidVel: 0.0)
        let flushed = rec.flushPending(at: 1.80)
        check(flushed.contains(.knock(side: .left, count: 3)), "Triple knock must flush .knock(count: 3)")
        if case .knockPattern(let delays, let side) = flushed.last {
            check(side == .left && delays.count == 2, "Triple knock must emit 2 inter-tap delays")
            check(abs(delays[0] - 0.18) < 0.01 && abs(delays[1] - 0.22) < 0.01, "Inter-tap pattern delays must preserve cadence")
        } else {
            check(false, "Triple knock flush must emit .knockPattern")
        }

        let duel = KnockDuelStateMachine()
        // Exchange 1: "раз-два" -> Mac mirrors [0.18]
        let act1 = duel.ingestKnockPattern(delays: [0.18], at: 10.0)
        check(act1 == .playEcho(delays: [0.18], challengeAfter: nil, level: 1), "First knock pattern must echo user rhythm")
        // Anti-self-excitation: knock arriving inside motor echo lockout MUST be ignored!
        check(duel.ingestKnockPattern(delays: [0.18], at: 10.12) == nil, "Knock during self-echo lockout must be ignored")
        // Exchange 2 after lockout: Mac echoes AND throws counter-challenge!
        let act2 = duel.ingestKnockPattern(delays: [0.16, 0.20], at: 11.2)
        if case .playEcho(let echoed, let challenge, _) = act2 {
            check(echoed == [0.16, 0.20] && challenge != nil, "Every 2nd exchange must escalate into Mac rhythm challenge")
        } else {
            check(false, "Second knock exchange must echo and challenge")
        }
        // User answers the challenge on time after lockout -> Streak++
        if case .awaitingChallenge(let target, _) = duel.phase {
            let replyTime = duel.lockoutUntil + 0.3
            let winAct = duel.ingestKnockPattern(delays: target, at: replyTime)
            if case .playWin(let streak, _, _) = winAct {
                check(streak == 1, "Matching challenge cadence must increment duel streak")
            } else {
                check(false, "Matching challenge rhythm must emit .playWin")
            }
            // Mismatch resets streak gracefully
            let missTime = duel.lockoutUntil + 0.3
            let missAct = duel.ingestKnockPattern(delays: [0.11, 0.11, 0.11, 0.11, 0.11], at: missTime)
            check(missAct == .playMissNudge && duel.streak == 0, "Mismatched reply must trigger miss nudge and reset streak")
        } else {
            check(false, "Expected .awaitingChallenge phase after 2nd exchange")
        }

        print("ALL CANON-HD-01 INVARIANTS PASSED")
        exit(0)
    }
}
