import Foundation

protocol DialogueDirectorDelegate: AnyObject {
    func directorCurrentMoods() -> (eve: CompanionMood, walle: CompanionMood)
}

struct PlannedUtterance {
    var utterance: Utterance
    var priority: UtterancePriority
    var bargeIn: Bool = false
    var forceFeltOverride: Bool = false
    var deferredOnLift: Utterance? = nil
}

struct DialoguePlan {
    var utterances: [PlannedUtterance] = []
    var eveDelta: CompanionMood? = nil
    var walleDelta: CompanionMood? = nil
}

/// Floor-control turn-taking & mood director for EVE, WALL·E, and WALL·E ↔ EVE duets.
final class DialogueDirector {
    weak var delegate: DialogueDirectorDelegate?

    private var floorHolder: CompanionCharacter = .eve
    private var nextBanterThresholdSec: Double = 32.0
    private var lastBanterTime: TimeInterval = 0
    private var lastStrokeJealousyTime: TimeInterval = 0
    private var lastTiltTime: TimeInterval = 0
    private var banterIndex: Int = 0

    func resetIdleTimer() {
        lastBanterTime = Date().timeIntervalSinceReferenceDate
        nextBanterThresholdSec = Double.random(in: 20.0...55.0)
    }

    func utteranceForOpen(character: CompanionCharacter) -> Utterance {
        let moods: (eve: CompanionMood, walle: CompanionMood) = delegate?.directorCurrentMoods() ?? (eve: CompanionMood(), walle: CompanionMood())
        switch character {
        case .eve:
            floorHolder = .eve
            return EveVoice.utterance(for: .wake, maxPressure: 0, feltOnly: false, mood: moods.eve)
        case .walle:
            floorHolder = .walle
            return WalleVoice.utterance(for: .morningWake, maxPressure: 0, feltOnly: false, mood: moods.walle)
        case .duo:
            floorHolder = .walle
            return WalleVoice.utterance(for: .morningWake, maxPressure: 0, feltOnly: false, mood: moods.walle)
        }
    }

    func handle(
        event: SensorEvent,
        character: CompanionCharacter,
        maxPressure: Double,
        touchingGlass: Bool
    ) -> DialoguePlan {
        let moods: (eve: CompanionMood, walle: CompanionMood) = delegate?.directorCurrentMoods() ?? (eve: CompanionMood(), walle: CompanionMood())
        let now = Date().timeIntervalSinceReferenceDate
        var plan = DialoguePlan()

        switch event {
        case .tap(let x, let pressure):
            let p = max(pressure, maxPressure)
            let target = resolveAddressee(character: character, x: x)
            floorHolder = target
            if target == .eve {
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .curious, maxPressure: p, feltOnly: touchingGlass, mood: moods.eve),
                    priority: .response
                ))
            } else {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .eh, maxPressure: p, feltOnly: touchingGlass, mood: moods.walle),
                    priority: .response
                ))
            }

        case .doubleTap(let x):
            let target = resolveAddressee(character: character, x: x)
            if character == .duo {
                floorHolder = .eve
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .intro, maxPressure: maxPressure, feltOnly: false, mood: moods.eve),
                    priority: .response,
                    bargeIn: true
                ))
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .tada, maxPressure: maxPressure, feltOnly: false, mood: moods.walle),
                    priority: .response
                ))
            } else if target == .eve {
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .intro, maxPressure: maxPressure, feltOnly: false, mood: moods.eve),
                    priority: .response,
                    bargeIn: true
                ))
            } else {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .tada, maxPressure: maxPressure, feltOnly: false, mood: moods.walle),
                    priority: .response,
                    bargeIn: true
                ))
            }

        case .stroke(let x, _, let pressure):
            let p = max(pressure, maxPressure)
            let target = resolveAddressee(character: character, x: x)
            floorHolder = target
            if target == .eve {
                let deferred = EveVoice.utterance(for: .purr, maxPressure: p, feltOnly: false, mood: moods.eve)
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .purr, maxPressure: p, feltOnly: touchingGlass, mood: moods.eve),
                    priority: .response,
                    deferredOnLift: touchingGlass ? deferred : nil
                ))
                plan.eveDelta = CompanionMood(valence: 0.06, arousal: 0.02, trust: 0.08)
                // Jealousy: petting EVE's side makes WALL·E say "Eh?"
                if character == .duo, x > 0.56, now - lastStrokeJealousyTime > 3.2 {
                    lastStrokeJealousyTime = now
                    plan.utterances.append(PlannedUtterance(
                        utterance: WalleVoice.utterance(for: .eh, maxPressure: p * 0.5, feltOnly: false, mood: moods.walle),
                        priority: .banter
                    ))
                    plan.walleDelta = CompanionMood(valence: -0.02, arousal: 0.05, trust: 0.0)
                }
            } else {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .whirrClick, maxPressure: p, feltOnly: touchingGlass, mood: moods.walle),
                    priority: .response,
                    deferredOnLift: touchingGlass ? WalleVoice.utterance(for: .shy, maxPressure: p, feltOnly: false, mood: moods.walle) : nil
                ))
                plan.walleDelta = CompanionMood(valence: 0.07, arousal: 0.03, trust: 0.08)
                // Jealousy: petting WALL·E's side makes EVE say "Hm?"
                if character == .duo, x < 0.44, now - lastStrokeJealousyTime > 3.2 {
                    lastStrokeJealousyTime = now
                    plan.utterances.append(PlannedUtterance(
                        utterance: EveVoice.utterance(for: .curious, maxPressure: p * 0.5, feltOnly: false, mood: moods.eve),
                        priority: .banter
                    ))
                }
            }

        case .tickle(let x):
            let target = resolveAddressee(character: character, x: x)
            if character == .duo {
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .giggle, maxPressure: maxPressure, feltOnly: false, mood: moods.eve),
                    priority: .response,
                    bargeIn: true
                ))
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .treads(tiltNorm: 0.5), maxPressure: maxPressure, feltOnly: false, mood: moods.walle),
                    priority: .response
                ))
            } else if target == .eve {
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .giggle, maxPressure: maxPressure, feltOnly: false, mood: moods.eve),
                    priority: .response,
                    bargeIn: true
                ))
            } else {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .treads(tiltNorm: 0.65), maxPressure: maxPressure, feltOnly: false, mood: moods.walle),
                    priority: .response,
                    bargeIn: true
                ))
            }
            plan.eveDelta = CompanionMood(valence: 0.10, arousal: 0.12, trust: 0.04)
            plan.walleDelta = CompanionMood(valence: 0.08, arousal: 0.12, trust: 0.04)

        case .rest(let x, let pressure):
            let p = max(pressure, maxPressure)
            let target = resolveAddressee(character: character, x: x)
            if target == .eve {
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .purr, maxPressure: p, feltOnly: touchingGlass, mood: moods.eve),
                    priority: .response,
                    deferredOnLift: touchingGlass ? EveVoice.utterance(for: .purr, maxPressure: p, feltOnly: false, mood: moods.eve) : nil
                ))
            } else {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .shy, maxPressure: p, feltOnly: touchingGlass, mood: moods.walle),
                    priority: .response
                ))
            }

        case .forcePress(let x, let pressure):
            let p = max(pressure, maxPressure)
            let target = resolveAddressee(character: character, x: x)
            floorHolder = target
            if target == .eve {
                // Force Touch on EVE shifts purr -> excited giggle -> playful plasma cannon!
                let shifted = EveVoice.utterance(for: .purr, maxPressure: max(0.45, p), feltOnly: false, mood: moods.eve)
                plan.utterances.append(PlannedUtterance(
                    utterance: shifted,
                    priority: .forceAction,
                    bargeIn: true,
                    forceFeltOverride: true
                ))
                plan.eveDelta = CompanionMood(valence: 0.08, arousal: 0.20, trust: 0.02)
            } else {
                // Force Touch on WALL·E fires trash compactor crunch proportional to pressure!
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .compactTrash(pressure: p), maxPressure: p, feltOnly: false, mood: moods.walle),
                    priority: .forceAction,
                    bargeIn: true,
                    forceFeltOverride: true
                ))
                if character == .duo {
                    plan.utterances.append(PlannedUtterance(
                        utterance: EveVoice.utterance(for: .scan, maxPressure: p, feltOnly: false, mood: moods.eve),
                        priority: .banter
                    ))
                }
                plan.walleDelta = CompanionMood(valence: 0.06, arousal: 0.16, trust: 0.04)
            }

        case .handHold(let pressure):
            let p = max(pressure, maxPressure)
            // Spark duet using two pure tones [(eveHz, 0.55), (walleHz, 0.45)]
            plan.utterances.append(PlannedUtterance(
                utterance: WalleVoice.duetNote(eveHz: EveVoice.b5, walleHz: 466.0, dur: 0.30, level: 0.85, pressure: p),
                priority: .forceAction,
                bargeIn: true,
                forceFeltOverride: true
            ))
            plan.utterances.append(PlannedUtterance(
                utterance: WalleVoice.duetNote(eveHz: EveVoice.d6, walleHz: 523.0, dur: 0.34, level: 0.90, pressure: p),
                priority: .forceAction,
                forceFeltOverride: true
            ))
            plan.utterances.append(PlannedUtterance(
                utterance: EveVoice.utterance(for: .giggle, maxPressure: p, feltOnly: false, mood: moods.eve),
                priority: .response
            ))
            plan.utterances.append(PlannedUtterance(
                utterance: WalleVoice.utterance(for: .shy, maxPressure: p, feltOnly: false, mood: moods.walle),
                priority: .response
            ))
            plan.eveDelta = CompanionMood(valence: 0.18, arousal: 0.10, trust: 0.16)
            plan.walleDelta = CompanionMood(valence: 0.18, arousal: 0.08, trust: 0.16)

        case .tilt(let roll, _):
            guard now - lastTiltTime > 0.35, abs(roll) > 6.0 else { break }
            lastTiltTime = now
            let tiltNorm = min(1.0, max(0.0, (abs(roll) - 6.0) / 28.0))
            if character == .eve {
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.flight(rollDeg: roll, maxPressure: maxPressure),
                    priority: .response
                ))
            } else {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .treads(tiltNorm: tiltNorm), maxPressure: maxPressure, feltOnly: touchingGlass, mood: moods.walle),
                    priority: .response
                ))
            }

        case .shake:
            if character == .eve {
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .directive, maxPressure: maxPressure, feltOnly: false, mood: moods.eve),
                    priority: .surprise,
                    bargeIn: true
                ))
            } else if character == .walle {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .cubeScare, maxPressure: maxPressure, feltOnly: false, mood: moods.walle),
                    priority: .surprise,
                    bargeIn: true
                ))
            } else {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .cubeScare, maxPressure: maxPressure, feltOnly: false, mood: moods.walle),
                    priority: .surprise,
                    bargeIn: true
                ))
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .plasmaCannon, maxPressure: max(0.8, maxPressure), feltOnly: false, mood: moods.eve),
                    priority: .surprise
                ))
            }
            plan.eveDelta = CompanionMood(valence: -0.10, arousal: 0.25, trust: -0.08)
            plan.walleDelta = CompanionMood(valence: -0.18, arousal: 0.22, trust: -0.12)

        case .knock(let side, let count):
            if count >= 3 {
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .plasmaCannon, maxPressure: max(0.8, maxPressure), feltOnly: false, mood: moods.eve),
                    priority: .surprise,
                    bargeIn: true
                ))
                break
            }
            let target: CompanionCharacter = (character != .duo) ? character : (side == .left ? .walle : .eve)
            if target == .eve {
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .surprised, maxPressure: maxPressure, feltOnly: false, mood: moods.eve),
                    priority: .surprise,
                    bargeIn: true
                ))
            } else {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .wooaah, maxPressure: maxPressure, feltOnly: false, mood: moods.walle),
                    priority: .surprise,
                    bargeIn: true
                ))
            }

        case .knockPattern:
            break

        case .lidOpened:
            plan.utterances.append(PlannedUtterance(
                utterance: utteranceForOpen(character: character),
                priority: .response,
                bargeIn: true
            ))
            if character == .duo {
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .callWalle, maxPressure: 0, feltOnly: false, mood: moods.eve),
                    priority: .response
                ))
            }

        case .lidClosing:
            plan.utterances.append(PlannedUtterance(
                utterance: EveVoice.utterance(for: .dormant, maxPressure: 0, feltOnly: false, mood: moods.eve),
                priority: .response,
                bargeIn: true
            ))

        case .lidPeek:
            plan.utterances.append(PlannedUtterance(
                utterance: EveVoice.utterance(for: .curious, maxPressure: 0, feltOnly: false, mood: moods.eve),
                priority: .response
            ))

        case .lidNod:
            plan.utterances.append(PlannedUtterance(
                utterance: WalleVoice.utterance(for: .tada, maxPressure: maxPressure, feltOnly: false, mood: moods.walle),
                priority: .response
            ))

        case .lidSnap:
            plan.utterances.append(PlannedUtterance(
                utterance: EveVoice.utterance(for: .surprised, maxPressure: maxPressure, feltOnly: false, mood: moods.eve),
                priority: .surprise,
                bargeIn: true
            ))

        case .charger(let connected):
            if connected {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .solarChargeChime, maxPressure: maxPressure, feltOnly: false, mood: moods.walle),
                    priority: .response,
                    bargeIn: true
                ))
                if character == .duo {
                    plan.utterances.append(PlannedUtterance(
                        utterance: EveVoice.utterance(for: .giggle, maxPressure: maxPressure, feltOnly: false, mood: moods.eve),
                        priority: .banter
                    ))
                }
            }

        case .battery(let pct):
            if pct < 20 {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .lowBattery, maxPressure: 0, feltOnly: false, mood: moods.walle),
                    priority: .response
                ))
            } else if pct >= 100 {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .solarChargeChime, maxPressure: 0, feltOnly: false, mood: moods.walle),
                    priority: .response
                ))
            }

        case .thermal:
            break

        case .systemWillSleep, .systemWillPowerOff:
            if character != .walle {
                plan.utterances.append(PlannedUtterance(
                    utterance: EveVoice.utterance(for: .dormant, maxPressure: 0.1, feltOnly: false, mood: moods.eve),
                    priority: .response,
                    bargeIn: true
                ))
            } else {
                plan.utterances.append(PlannedUtterance(
                    utterance: WalleVoice.utterance(for: .lowBattery, maxPressure: 0.1, feltOnly: false, mood: moods.walle),
                    priority: .response,
                    bargeIn: true
                ))
            }
        }

        return plan
    }

    func idleTick(
        idleSeconds: Double,
        character: CompanionCharacter,
        eveMood: CompanionMood,
        walleMood: CompanionMood
    ) -> [PlannedUtterance]? {
        guard idleSeconds >= nextBanterThresholdSec else { return nil }
        let now = Date().timeIntervalSinceReferenceDate
        guard now - lastBanterTime >= 18.0 else { return nil }
        lastBanterTime = now
        nextBanterThresholdSec = Double.random(in: 20.0...60.0)
        banterIndex += 1

        switch character {
        case .eve:
            return [
                PlannedUtterance(
                    utterance: EveVoice.utterance(for: .scan, maxPressure: 0.1, feltOnly: false, mood: eveMood),
                    priority: .banter
                )
            ]
        case .walle:
            return [
                PlannedUtterance(
                    utterance: WalleVoice.utterance(for: banterIndex % 2 == 0 ? .whirrClick : .treads(tiltNorm: 0.25), maxPressure: 0.1, feltOnly: false, mood: walleMood),
                    priority: .banter
                )
            ]
        case .duo:
            if banterIndex % 2 == 0 {
                return [
                    PlannedUtterance(
                        utterance: EveVoice.utterance(for: .callWalle, maxPressure: 0.1, feltOnly: false, mood: eveMood),
                        priority: .banter
                    ),
                    PlannedUtterance(
                        utterance: WalleVoice.utterance(for: .shy, maxPressure: 0.1, feltOnly: false, mood: walleMood),
                        priority: .banter
                    ),
                    PlannedUtterance(
                        utterance: EveVoice.utterance(for: .giggle, maxPressure: 0.2, feltOnly: false, mood: eveMood),
                        priority: .banter
                    ),
                ]
            } else {
                return [
                    PlannedUtterance(
                        utterance: WalleVoice.utterance(for: .eh, maxPressure: 0.1, feltOnly: false, mood: walleMood),
                        priority: .banter
                    ),
                    PlannedUtterance(
                        utterance: EveVoice.utterance(for: .curious, maxPressure: 0.1, feltOnly: false, mood: eveMood),
                        priority: .banter
                    ),
                ]
            }
        }
    }

    private func resolveAddressee(character: CompanionCharacter, x: Float) -> CompanionCharacter {
        switch character {
        case .eve: return .eve
        case .walle: return .walle
        case .duo: return (x < 0.5) ? .walle : .eve
        }
    }
}
