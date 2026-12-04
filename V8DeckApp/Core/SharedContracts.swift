import Foundation
import simd

// MARK: - Canonical Shared Contracts (CANON-HD-01)

enum EngineLayout: String, Codable {
    case inline, v, boxer, w, rotary
}

enum EngineCategory: String, CaseIterable, Codable {
    case fourFive = "4–5 cyl"
    case sixRotary = "6 cyl & Rotary"
    case v8w8 = "V8 & W8"
    case v10 = "V10"
    case v12w12 = "V12 & W12"
}

struct EngineProfile: Identifiable {
    let id: String
    let name: String
    let shortName: String
    let category: EngineCategory
    let cylinders: Int
    let layout: EngineLayout
    let bankAngleDeg: Double
    let firingDeg: [Double]
    let intervalLabel: String
    let specNote: String
    let defaultIdleHz: Double
    let maxRpm: Double
    let pitchScale: Double
    let lopeAmp: [Double]
    let lopeTiming: [Double]
    let h2: Double
    let h3Base: Double
    let h3Gas: Double
    let turboWhistle: Double
    let roughnessFloor: Double
}

enum SoundPreset: String, CaseIterable {
    case valkyries = "Політ валькірій"
    case scifi = "Sci-Fi PC"
    case scifiLow = "Крх-Крх Low"
    case sweep = "Sweep 100–4k"
}

enum EngineFSMState: String, Codable {
    case offManual = "OFF"
    case parkedAuto = "PARKED"
    case cranking = "CRANK"
    case ignition = "IGN"
    case catchRev = "CATCH"
    case warmUp = "WARMUP"
    case runningIdle = "IDLE"
    case runningLight = "LIGHT"
    case runningCruise = "CRUISE"
    case runningPull = "PULL"
    case stopping = "STOPPING"
}

enum MixerBand: String, CaseIterable, Identifiable {
    case tick = "Тік"
    case fundamental = "База"
    case h2 = "H2"
    case h3 = "H3"
    case turbo = "Турбо"
    case overrun = "Відстріли"

    var id: String { rawValue }
}

struct MixerBandConfig: Equatable {
    var gain: Double = 1.0
    var muted: Bool = false
    var solo: Bool = false
}

struct MixerSettings: Equatable {
    var bands: [MixerBand: MixerBandConfig] = Dictionary(
        uniqueKeysWithValues: MixerBand.allCases.map { ($0, MixerBandConfig()) }
    )
    var master: Double = 1.0
    var bandPassMinHz: Double = 45.0
    var bandPassMaxHz: Double = 2400.0
    var avoidDeadSpots: Bool = true
    var integerPeriodPackets: Bool = true
    var abLoopActive: Bool = false

    func effectiveGain(for band: MixerBand) -> Double {
        let anySolo = bands.values.contains { $0.solo }
        guard let cfg = bands[band] else { return 0 }
        if cfg.muted { return 0 }
        if anySolo && !cfg.solo { return 0 }
        return max(0, min(1.5, cfg.gain))
    }
}

enum LidControlMode: String, CaseIterable {
    case off = "Вимк"
    case springLever = "Пружинний важіль"
    case fixedThrottle = "Фіксована заслінка"
    case starterCord = "Шнур стартера"
}

enum QuietProfile: String, CaseIterable {
    case garage = "Гараж (100%)"
    case office = "Офіс (22%)"
    case lap = "На колінах (Boost)"

    var masterScale: Double {
        switch self {
        case .garage: return 1.0
        case .office: return 0.22
        case .lap: return 1.0
        }
    }
}

struct LiveTelemetry {
    var crankDeg: Double = 0
    var firingIdx: Int = -1
    var rpm: Double = 0
    var hz: Double = 54
    var gas: Double = 0
    var boostPressure: Double = 0
    var gear: Int = 1
    var fsmState: EngineFSMState = .offManual
    var cpuLoad: Double = 0
    var bankLeftHeat: Double = 0
    var bankRightHeat: Double = 0
    var shiftFlash: Bool = false
    var overrunPop: Bool = false
    var firingPulseTime: UInt64 = 0
}

// MARK: - Motor Arbiter Contracts

enum MotorClient: String {
    case engine, companion, lab, preset, living
}

protocol MotorLeaseHandling: AnyObject {
    var client: MotorClient { get }
    var isRevoked: Bool { get }
    func play(_ tones: [(hz: Double, amp: Double)], ms: Double, level: Float)
    func lastActuationTimeNs() -> UInt64
}

// MARK: - Sensor Contracts

struct TouchContact: Equatable {
    var id: Int32
    var x: Float
    var y: Float
    var size: Float
    var pressure: Float
    var down: Bool
}

enum KnockSide: String, Equatable {
    case left, right, center
}

struct SensorFrame {
    var touches: [TouchContact] = []
    var maxPressure: Double = 0.0
    var lidDeg: Double? = nil
    var lidVel: Double = 0.0
    var gravity: SIMD3<Double>? = nil
    var gyro: SIMD3<Double>? = nil
    var rollDeg: Double = 0.0
    var pitchDeg: Double = 0.0
    var yawDeltaDeg: Double = 0.0
    var batteryPercent: Int = 100
    var onACPower: Bool = true
    var thermalState: ProcessInfo.ThermalState = .nominal
    var micActive: Bool = false
    var imuConnected: Bool = false
    var lidConnected: Bool = false
    var touchConnected: Bool = false
    var timestamp: Double = 0.0
}

enum SensorEvent: Equatable {
    case tap(x: Float, pressure: Double)
    case doubleTap(x: Float)
    case stroke(x: Float, speed: Double, pressure: Double)
    case tickle(x: Float)
    case rest(x: Float, pressure: Double)
    case forcePress(x: Float, pressure: Double)
    case handHold(pressure: Double)
    case tilt(roll: Double, pitch: Double)
    case shake
    case knock(side: KnockSide, count: Int)
    case knockPattern(delays: [Double], side: KnockSide)
    case lidOpened
    case lidClosing
    case lidPeek
    case lidNod
    case lidSnap
    case charger(Bool)
    case battery(Int)
    case thermal(ProcessInfo.ThermalState)
    case systemWillSleep
    case systemWillPowerOff
}

// MARK: - Companion & BotLab Contracts

enum CompanionCharacter: String, CaseIterable {
    case eve = "EVE"
    case walle = "WALL·E"
    case duo = "WALL·E ↔ EVE"
}

enum EyeOverlay: String {
    case none, crosshair, scanline, plantDot, sun, cube, blush
}

struct EyeCue: Equatable {
    var character: CompanionCharacter = .duo
    var stateLabel: String = "IDLE"
    var openness: Double = 0.85
    var tiltLeftDeg: Double = 0
    var tiltRightDeg: Double = 0
    var smile: Double = 0.15
    var squint: Double = 0
    var size: Double = 1.0
    var glow: Double = 0.6
    var gazeX: Double = 0
    var gazeY: Double = 0
    var irisRadius: Double = 0.65
    var ringAngleDeg: Double = 0
    var browPlateDeg: Double = 0
    var neckHeight: Double = 0.85
    var overlay: EyeOverlay = .none
    var pressurePulse: Double = 0
}

enum BotLabKind: String, CaseIterable, Identifiable {
    case airlock = "Шлюз зорельота"
    case fidgetSafe = "Фіджет-сейф"
    case accordion = "Акордеон-кришка"
    case spiritLevel = "Звуковий рівень"
    case plantHunt = "Пошук рослини"
    case typewriter = "Друкарська машинка"

    var id: String { rawValue }
}

struct LabVisualSnapshot: Equatable {
    var kind: BotLabKind = .airlock
    var title: String = ""
    var subtitle: String = ""
    var primaryMetric: String = ""
    var secondaryMetric: String = ""
    var progress: Double = 0
    var pressure: Double = 0
    var ballX: Double = 0
    var ballY: Double = 0
    var safeDialPos: Int = 0
    var safeTargetPos: Int = 18
    var safeUnlocked: Bool = false
    var activeAlert: Bool = false
}

// MARK: - Engine Catalog

let allEngines: [EngineProfile] = [
    EngineProfile(
        id: "muscle-v8", name: "Old Muscle V8 (Cross-Plane)", shortName: "Muscle V8",
        category: .v8w8, cylinders: 8, layout: .v, bankAngleDeg: 90,
        firingDeg: [0, 90, 180, 270, 360, 450, 540, 630],
        intervalLabel: "90° Cross-Plane Lope", specNote: "90° V8 · кулачкове «буль-буль»",
        defaultIdleHz: 54, maxRpm: 5800, pitchScale: 1.0,
        lopeAmp: [1.00, 0.52, 0.90, 0.42, 0.96, 0.56, 0.84, 0.46],
        lopeTiming: [0.84, 1.16, 0.82, 1.18, 0.86, 1.14, 0.84, 1.16],
        h2: 0.72, h3Base: 0.30, h3Gas: 0.70, turboWhistle: 0.0, roughnessFloor: 0.18
    ),
    EngineProfile(
        id: "bmw-b48", name: "BMW X3 30i (B48 2.0T)", shortName: "BMW X3 B48",
        category: .fourFive, cylinders: 4, layout: .inline, bankAngleDeg: 0,
        firingDeg: [0, 180, 360, 540],
        intervalLabel: "180° Even I4 · TwinScroll", specNote: "B48B20 · 4 цил · ~258–270 к.с.",
        defaultIdleHz: 60, maxRpm: 6800, pitchScale: 1.15,
        lopeAmp: [1.00, 0.94, 0.98, 0.93],
        lopeTiming: [1.0, 1.0, 1.0, 1.0],
        h2: 0.55, h3Base: 0.20, h3Gas: 0.55, turboWhistle: 0.28, roughnessFloor: 0.05
    ),
    EngineProfile(
        id: "v4-90", name: "V4 90° (Ducati / Fulvia)", shortName: "V4 90°",
        category: .fourFive, cylinders: 4, layout: .v, bankAngleDeg: 90,
        firingDeg: [0, 180, 270, 450],
        intervalLabel: "180° / 90° / 180° / 270° Odd", specNote: "90° V4 · нерівномірний спалах",
        defaultIdleHz: 62, maxRpm: 7800, pitchScale: 1.12,
        lopeAmp: [1.00, 0.82, 0.95, 0.78],
        lopeTiming: [1.0, 1.0, 1.0, 1.0],
        h2: 0.65, h3Base: 0.28, h3Gas: 0.62, turboWhistle: 0.0, roughnessFloor: 0.20
    ),
    EngineProfile(
        id: "boxer-h4", name: "Subaru Boxer H4 (EJ25)", shortName: "Boxer H4",
        category: .fourFive, cylinders: 4, layout: .boxer, bankAngleDeg: 180,
        firingDeg: [0, 180, 360, 540],
        intervalLabel: "180° Boxer · UEL Rumble", specNote: "180° опозитник · нерівна випускна",
        defaultIdleHz: 54, maxRpm: 7000, pitchScale: 0.96,
        lopeAmp: [1.00, 0.60, 0.96, 0.56],
        lopeTiming: [0.91, 1.09, 0.91, 1.09],
        h2: 0.75, h3Base: 0.34, h3Gas: 0.65, turboWhistle: 0.15, roughnessFloor: 0.25
    ),
    EngineProfile(
        id: "audi-i5", name: "Audi 2.5 TFSI (Inline-5)", shortName: "Audi I5",
        category: .fourFive, cylinders: 5, layout: .inline, bankAngleDeg: 0,
        firingDeg: [0, 144, 288, 432, 576],
        intervalLabel: "144° Even I5 (2.5-Order)", specNote: "1-2-4-5-3 · фірмовий рик 5 цил",
        defaultIdleHz: 60, maxRpm: 7400, pitchScale: 1.22,
        lopeAmp: [1.00, 0.86, 0.94, 0.82, 0.92],
        lopeTiming: [0.97, 1.03, 0.98, 1.02, 1.00],
        h2: 0.62, h3Base: 0.38, h3Gas: 0.75, turboWhistle: 0.22, roughnessFloor: 0.12
    ),
    EngineProfile(
        id: "vw-vr5", name: "VW VR5 (15° Staggered V5)", shortName: "VW VR5",
        category: .fourFive, cylinders: 5, layout: .v, bankAngleDeg: 15,
        firingDeg: [0, 129, 288, 417, 576],
        intervalLabel: "129° / 159° VR5 Stagger", specNote: "15° вузький розвал · VR5",
        defaultIdleHz: 56, maxRpm: 6600, pitchScale: 1.12,
        lopeAmp: [1.00, 0.84, 0.94, 0.80, 0.92],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0],
        h2: 0.64, h3Base: 0.32, h3Gas: 0.64, turboWhistle: 0.0, roughnessFloor: 0.15
    ),
    EngineProfile(
        id: "v6-60", name: "V6 60° (Nissan VQ / Busso)", shortName: "V6 60°",
        category: .sixRotary, cylinders: 6, layout: .v, bankAngleDeg: 60,
        firingDeg: [0, 120, 240, 360, 480, 600],
        intervalLabel: "120° Even V6", specNote: "60° V6 · чистий трубний тембр",
        defaultIdleHz: 58, maxRpm: 7400, pitchScale: 1.20,
        lopeAmp: [1.00, 0.92, 0.97, 0.91, 0.96, 0.93],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        h2: 0.58, h3Base: 0.34, h3Gas: 0.68, turboWhistle: 0.0, roughnessFloor: 0.06
    ),
    EngineProfile(
        id: "v6-90-odd", name: "V6 90° Odd-Fire (PRV)", shortName: "V6 Odd",
        category: .sixRotary, cylinders: 6, layout: .v, bankAngleDeg: 90,
        firingDeg: [0, 90, 240, 330, 480, 570],
        intervalLabel: "90° / 150° Odd-Fire V6", specNote: "90° V6 · асиметричний такт",
        defaultIdleHz: 54, maxRpm: 6400, pitchScale: 1.04,
        lopeAmp: [1.00, 0.74, 0.96, 0.70, 0.94, 0.72],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        h2: 0.68, h3Base: 0.30, h3Gas: 0.62, turboWhistle: 0.0, roughnessFloor: 0.22
    ),
    EngineProfile(
        id: "bmw-i6", name: "BMW B58 / 2JZ-GTE (Inline-6)", shortName: "I6 B58/2JZ",
        category: .sixRotary, cylinders: 6, layout: .inline, bankAngleDeg: 0,
        firingDeg: [0, 120, 240, 360, 480, 600],
        intervalLabel: "120° Balanced I6", specNote: "Рядна шістка · ідеальний баланс",
        defaultIdleHz: 56, maxRpm: 7500, pitchScale: 1.26,
        lopeAmp: [1.00, 0.97, 0.99, 0.96, 0.99, 0.97],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        h2: 0.52, h3Base: 0.26, h3Gas: 0.72, turboWhistle: 0.20, roughnessFloor: 0.04
    ),
    EngineProfile(
        id: "rotary-13b", name: "Mazda 13B Rotary (Bridgeport)", shortName: "Rotary 13B",
        category: .sixRotary, cylinders: 3, layout: .rotary, bankAngleDeg: 0,
        firingDeg: [0, 120, 240],
        intervalLabel: "120° Rotor · Brap-Brap", specNote: "Ванкель · роторні «брап-брап»",
        defaultIdleHz: 68, maxRpm: 9000, pitchScale: 1.48,
        lopeAmp: [1.00, 0.42, 0.88],
        lopeTiming: [0.82, 1.22, 0.96],
        h2: 0.80, h3Base: 0.45, h3Gas: 0.85, turboWhistle: 0.14, roughnessFloor: 0.08
    ),
    EngineProfile(
        id: "audi-a8-v8", name: "Audi A8 V8 (4.0 TFSI)", shortName: "Audi A8 V8",
        category: .v8w8, cylinders: 8, layout: .v, bankAngleDeg: 90,
        firingDeg: [0, 90, 180, 270, 360, 450, 540, 630],
        intervalLabel: "90° Cross-Plane BiTurbo", specNote: "90° V8 BiTurbo · стриманий бас",
        defaultIdleHz: 52, maxRpm: 6500, pitchScale: 1.02,
        lopeAmp: [1.00, 0.82, 0.96, 0.78, 0.98, 0.84, 0.94, 0.80],
        lopeTiming: [0.95, 1.05, 0.94, 1.06, 0.95, 1.05, 0.94, 1.06],
        h2: 0.62, h3Base: 0.22, h3Gas: 0.56, turboWhistle: 0.16, roughnessFloor: 0.10
    ),
    EngineProfile(
        id: "flat-v8", name: "Flat-Plane V8 (Ferrari 458)", shortName: "Flat-Plane V8",
        category: .v8w8, cylinders: 8, layout: .v, bankAngleDeg: 90,
        firingDeg: [0, 90, 180, 270, 360, 450, 540, 630],
        intervalLabel: "90° Flat-Plane 180° Crank", specNote: "Плоский колінвал · високий віск",
        defaultIdleHz: 66, maxRpm: 8800, pitchScale: 1.38,
        lopeAmp: [1.00, 0.96, 0.98, 0.95, 0.99, 0.96, 0.98, 0.95],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        h2: 0.60, h3Base: 0.42, h3Gas: 0.86, turboWhistle: 0.0, roughnessFloor: 0.05
    ),
    EngineProfile(
        id: "vw-w8", name: "VW Passat W8 (4.0L W8)", shortName: "Passat W8",
        category: .v8w8, cylinders: 8, layout: .w, bankAngleDeg: 72,
        firingDeg: [0, 75, 180, 255, 360, 435, 540, 615],
        intervalLabel: "75° / 105° W8 Stagger", specNote: "Два VR4 під 72° · рідкісний W8",
        defaultIdleHz: 58, maxRpm: 6800, pitchScale: 1.15,
        lopeAmp: [1.00, 0.86, 0.96, 0.84, 0.98, 0.86, 0.95, 0.82],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        h2: 0.60, h3Base: 0.30, h3Gas: 0.65, turboWhistle: 0.0, roughnessFloor: 0.10
    ),
    EngineProfile(
        id: "gallardo-1", name: "Lamborghini Gallardo 1 (5.0L Even)", shortName: "Gallardo 5.0",
        category: .v10, cylinders: 10, layout: .v, bankAngleDeg: 90,
        firingDeg: [0, 72, 144, 216, 288, 360, 432, 504, 576, 648],
        intervalLabel: "72° Even-Fire (18° Split-Pin)", specNote: "2003–2008 · рівні 72° · F1 виск",
        defaultIdleHz: 66, maxRpm: 8400, pitchScale: 1.44,
        lopeAmp: [1.00, 0.95, 0.98, 0.94, 0.99, 0.95, 0.98, 0.94, 0.97, 0.95],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        h2: 0.56, h3Base: 0.46, h3Gas: 0.90, turboWhistle: 0.0, roughnessFloor: 0.04
    ),
    EngineProfile(
        id: "gallardo-2", name: "Lamborghini Gallardo 2 LP560 (5.2L Odd)", shortName: "Gallardo 5.2",
        category: .v10, cylinders: 10, layout: .v, bankAngleDeg: 90,
        firingDeg: [0, 54, 144, 198, 288, 342, 432, 486, 576, 630],
        intervalLabel: "54° / 90° Odd-Fire (Shared Pin)", specNote: "2008+ LP560 · не в такт 54°/90°",
        defaultIdleHz: 62, maxRpm: 8600, pitchScale: 1.36,
        lopeAmp: [1.00, 0.80, 0.96, 0.78, 0.98, 0.82, 0.95, 0.78, 0.97, 0.80],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        h2: 0.64, h3Base: 0.42, h3Gas: 0.88, turboWhistle: 0.0, roughnessFloor: 0.12
    ),
    EngineProfile(
        id: "audi-s8-v10", name: "Audi S8 V10 (5.2 FSI Odd)", shortName: "Audi S8 V10",
        category: .v10, cylinders: 10, layout: .v, bankAngleDeg: 90,
        firingDeg: [0, 54, 144, 198, 288, 342, 432, 486, 576, 630],
        intervalLabel: "54° / 90° Odd-Fire V10", specNote: "5.2 FSI · глибший баритон 54°/90°",
        defaultIdleHz: 58, maxRpm: 7200, pitchScale: 1.18,
        lopeAmp: [1.00, 0.76, 0.95, 0.74, 0.97, 0.78, 0.94, 0.75, 0.96, 0.77],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        h2: 0.72, h3Base: 0.34, h3Gas: 0.72, turboWhistle: 0.0, roughnessFloor: 0.12
    ),
    EngineProfile(
        id: "viper-v10", name: "Dodge Viper V10 (8.4L Odd)", shortName: "Viper V10",
        category: .v10, cylinders: 10, layout: .v, bankAngleDeg: 90,
        firingDeg: [0, 54, 144, 198, 288, 342, 432, 486, 576, 630],
        intervalLabel: "54° / 90° Odd-Fire 8.4L", specNote: "8.4L OHV · брутальний 54°/90°",
        defaultIdleHz: 48, maxRpm: 6200, pitchScale: 0.84,
        lopeAmp: [1.00, 0.62, 0.92, 0.58, 0.96, 0.64, 0.90, 0.58, 0.94, 0.62],
        lopeTiming: [0.94, 1.06, 0.94, 1.06, 0.95, 1.05, 0.94, 1.06, 0.95, 1.05],
        h2: 0.78, h3Base: 0.32, h3Gas: 0.68, turboWhistle: 0.0, roughnessFloor: 0.22
    ),
    EngineProfile(
        id: "audi-a8-w12", name: "Audi A8 W12 (6.3 FSI)", shortName: "Audi A8 W12",
        category: .v12w12, cylinders: 12, layout: .w, bankAngleDeg: 72,
        firingDeg: [0, 52.5, 120, 172.5, 240, 292.5, 360, 412.5, 480, 532.5, 600, 652.5],
        intervalLabel: "52.5° / 67.5° W12 Turbine", specNote: "Два VR6 під 72° · оксамитова тяга",
        defaultIdleHz: 56, maxRpm: 6800, pitchScale: 1.24,
        lopeAmp: [1.00, 0.93, 0.98, 0.92, 0.99, 0.93, 0.98, 0.92, 0.99, 0.93, 0.98, 0.92],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        h2: 0.52, h3Base: 0.24, h3Gas: 0.58, turboWhistle: 0.0, roughnessFloor: 0.04
    ),
    EngineProfile(
        id: "v12-60", name: "60° V12 (Lambo / Ferrari)", shortName: "V12 60°",
        category: .v12w12, cylinders: 12, layout: .v, bankAngleDeg: 60,
        firingDeg: [0, 60, 120, 180, 240, 300, 360, 420, 480, 540, 600, 660],
        intervalLabel: "60° Even-Fire V12", specNote: "60° V12 · чистий крик суперкара",
        defaultIdleHz: 68, maxRpm: 8800, pitchScale: 1.56,
        lopeAmp: [1.00, 0.97, 0.99, 0.96, 0.99, 0.97, 0.99, 0.96, 0.99, 0.97, 0.99, 0.97],
        lopeTiming: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
        h2: 0.55, h3Base: 0.48, h3Gas: 0.92, turboWhistle: 0.0, roughnessFloor: 0.03
    ),
]
