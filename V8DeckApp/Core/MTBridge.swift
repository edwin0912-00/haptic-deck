import Darwin
import Foundation

// MARK: - Canonical MultitouchSupport Bridge (CANON-HD-01)

/// Single canonical `MTActuationActuate` C ABI in the entire codebase.
/// 5th parameter MUST be `Float` (not `Int32`) to preserve `arm64` `s1` register convention.
typealias MTActuationActuateFn = @convention(c) (
    UnsafeMutableRawPointer,
    UnsafeMutableRawPointer,
    UInt32,
    Float,
    Float
) -> Int32

private typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
private typealias MTDeviceGetDeviceIDFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt64>) -> Int32
private typealias MTDeviceIsBuiltInFn = @convention(c) (UnsafeMutableRawPointer) -> Bool
private typealias MTActuatorCreateFromDeviceIDFn = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
private typealias MTActuatorOpenFn = @convention(c) (CFTypeRef) -> Int32
private typealias MTActuatorCloseFn = @convention(c) (CFTypeRef) -> Int32
private typealias MTActuationCreateFromDictionaryFn = @convention(c) (CFDictionary, Int32) -> UnsafeMutableRawPointer?
private typealias MTContactFrameCallbackFn = @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafeMutableRawPointer?,
    Int32,
    Double,
    Int32
) -> Int32
private typealias MTRegisterContactFrameCallbackFn = @convention(c) (UnsafeMutableRawPointer, MTContactFrameCallbackFn) -> Void
private typealias MTDeviceStartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
private typealias MTDeviceStopFn = @convention(c) (UnsafeMutableRawPointer) -> Void

struct MTDeviceDescriptor: Equatable {
    let deviceID: UInt64
    let isBuiltIn: Bool
}

private final class CachedActuation {
    let pointer: UnsafeMutableRawPointer

    init(_ pointer: UnsafeMutableRawPointer) {
        self.pointer = pointer
    }

    deinit {
        Unmanaged<AnyObject>.fromOpaque(pointer).release()
    }
}

private struct WaveformCacheKey: Hashable {
    struct ToneKey: Hashable {
        let freqTenthsHz: Int
        let ampPercent: Int
    }

    let durationTenthsMs: Int
    let tones: [ToneKey]
}

final class MTBridge {
    static let shared = MTBridge()

    private let frameworkPath = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
    private let dlHandle: UnsafeMutableRawPointer?

    private let fnCreateList: MTDeviceCreateListFn?
    private let fnGetDeviceID: MTDeviceGetDeviceIDFn?
    private let fnIsBuiltIn: MTDeviceIsBuiltInFn?
    private let fnActuatorCreate: MTActuatorCreateFromDeviceIDFn?
    private let fnActuatorOpen: MTActuatorOpenFn?
    private let fnActuatorClose: MTActuatorCloseFn?
    private let fnActuationCreate: MTActuationCreateFromDictionaryFn?
    private let fnActuationActuate: MTActuationActuateFn?
    private let fnRegisterCallback: MTRegisterContactFrameCallbackFn?
    private let fnUnregisterCallback: MTRegisterContactFrameCallbackFn?
    private let fnDeviceStart: MTDeviceStartFn?
    private let fnDeviceStop: MTDeviceStopFn?

    private var lock = os_unfair_lock()
    private var retainedDevices: CFArray?
    private var openedMotor: CFTypeRef?
    private var openedMotorPtr: UnsafeMutableRawPointer?
    private var openedDeviceID: UInt64 = 0
    private var openedIsBuiltIn: Bool = false

    private var waveformCache: [WaveformCacheKey: CachedActuation] = [:]
    private var waveformCacheOrder: [WaveformCacheKey] = []
    private let maxCachedWaveforms = 512

    private var lastActuationNs: UInt64 = 0
    private var lastErrorMessage: String?

    private var touchListeners: [UUID: ([TouchContact]) -> Void] = [:]
    private var touchActiveDevices: [UnsafeMutableRawPointer] = []

    private init() {
        let handle = dlopen(frameworkPath, RTLD_LAZY)
        self.dlHandle = handle

        func resolve<T>(_ symbol: String, _ type: T.Type) -> T? {
            guard let handle, let ptr = dlsym(handle, symbol) else { return nil }
            return unsafeBitCast(ptr, to: type)
        }

        self.fnCreateList = resolve("MTDeviceCreateList", MTDeviceCreateListFn.self)
        self.fnGetDeviceID = resolve("MTDeviceGetDeviceID", MTDeviceGetDeviceIDFn.self)
        self.fnIsBuiltIn = resolve("MTDeviceIsBuiltIn", MTDeviceIsBuiltInFn.self)
        self.fnActuatorCreate = resolve("MTActuatorCreateFromDeviceID", MTActuatorCreateFromDeviceIDFn.self)
        self.fnActuatorOpen = resolve("MTActuatorOpen", MTActuatorOpenFn.self)
        self.fnActuatorClose = resolve("MTActuatorClose", MTActuatorCloseFn.self)
        self.fnActuationCreate = resolve("MTActuationCreateFromDictionary", MTActuationCreateFromDictionaryFn.self)
        self.fnActuationActuate = resolve("MTActuationActuate", MTActuationActuateFn.self)
        self.fnRegisterCallback = resolve("MTRegisterContactFrameCallback", MTRegisterContactFrameCallbackFn.self)
        self.fnUnregisterCallback = resolve("MTUnregisterContactFrameCallback", MTRegisterContactFrameCallbackFn.self)
        self.fnDeviceStart = resolve("MTDeviceStart", MTDeviceStartFn.self)
        self.fnDeviceStop = resolve("MTDeviceStop", MTDeviceStopFn.self)

        if let missing = missingCoreSymbolsDescription() {
            self.lastErrorMessage = missing
        }
    }

    deinit {
        unregisterAllTouchCallbacks()
        closeMotor()
    }

    var isAvailable: Bool {
        missingCoreSymbolsDescription() == nil
    }

    var isMotorOpen: Bool {
        os_unfair_lock_lock(&lock)
        let open = openedMotorPtr != nil
        os_unfair_lock_unlock(&lock)
        return open
    }

    var lastError: String? {
        os_unfair_lock_lock(&lock)
        let err = lastErrorMessage
        os_unfair_lock_unlock(&lock)
        return err
    }

    private func missingCoreSymbolsDescription() -> String? {
        guard dlHandle != nil else {
            return "MultitouchSupport.framework недоступний на цьому Mac."
        }
        var missing: [String] = []
        if fnCreateList == nil { missing.append("MTDeviceCreateList") }
        if fnGetDeviceID == nil { missing.append("MTDeviceGetDeviceID") }
        if fnActuatorCreate == nil { missing.append("MTActuatorCreateFromDeviceID") }
        if fnActuatorOpen == nil { missing.append("MTActuatorOpen") }
        if fnActuationCreate == nil { missing.append("MTActuationCreateFromDictionary") }
        if fnActuationActuate == nil { missing.append("MTActuationActuate") }
        if missing.isEmpty { return nil }
        return "Не знайдено функції MultitouchSupport: \(missing.joined(separator: ", "))."
    }

    @discardableResult
    func deviceList() -> [MTDeviceDescriptor] {
        guard let fnCreateList, let fnGetDeviceID else {
            setError(missingCoreSymbolsDescription() ?? "MTDeviceCreateList недоступний.")
            return []
        }
        guard let list = fnCreateList()?.takeRetainedValue() else {
            os_unfair_lock_lock(&lock)
            retainedDevices = nil
            os_unfair_lock_unlock(&lock)
            return []
        }
        os_unfair_lock_lock(&lock)
        retainedDevices = list
        os_unfair_lock_unlock(&lock)

        var descriptors: [MTDeviceDescriptor] = []
        let count = CFArrayGetCount(list)
        descriptors.reserveCapacity(count)
        for i in 0..<count {
            guard let raw = CFArrayGetValueAtIndex(list, i) else { continue }
            let dev = UnsafeMutableRawPointer(mutating: raw)
            var id: UInt64 = 0
            guard fnGetDeviceID(dev, &id) == 0 else { continue }
            let builtIn = fnIsBuiltIn?(dev) ?? false
            descriptors.append(MTDeviceDescriptor(deviceID: id, isBuiltIn: builtIn))
        }
        return descriptors
    }

    @discardableResult
    func openMotor(preferExternal: Bool) -> Bool {
        if let err = missingCoreSymbolsDescription() {
            setError(err)
            return false
        }
        os_unfair_lock_lock(&lock)
        if openedMotorPtr != nil {
            os_unfair_lock_unlock(&lock)
            return true
        }
        os_unfair_lock_unlock(&lock)

        guard let fnActuatorCreate, let fnActuatorOpen else { return false }

        let descriptors = deviceList()
        let filtered = preferExternal ? descriptors.filter { !$0.isBuiltIn } : descriptors
        let ordered = filtered.sorted { $0.isBuiltIn && !$1.isBuiltIn }

        for desc in ordered {
            guard let ref = fnActuatorCreate(desc.deviceID)?.takeRetainedValue() else { continue }
            if fnActuatorOpen(ref) == 0 {
                let ptr = Unmanaged.passUnretained(ref as AnyObject).toOpaque()
                os_unfair_lock_lock(&lock)
                openedMotor = ref
                openedMotorPtr = ptr
                openedDeviceID = desc.deviceID
                openedIsBuiltIn = desc.isBuiltIn
                lastErrorMessage = nil
                os_unfair_lock_unlock(&lock)
                return true
            }
        }

        setError(
            preferExternal
                ? "Зовнішній Magic Trackpad (Force Touch) не знайдено."
                : "Вбудований або зовнішній Force Touch трекпад не знайдено."
        )
        return false
    }

    func closeMotor() {
        os_unfair_lock_lock(&lock)
        let motor = openedMotor
        openedMotor = nil
        openedMotorPtr = nil
        openedDeviceID = 0
        openedIsBuiltIn = false
        os_unfair_lock_unlock(&lock)

        if let motor {
            _ = fnActuatorClose?(motor)
        }
    }

    func play(_ tones: [(hz: Double, amp: Double)], ms: Double, level: Float) {
        guard let fnActuationActuate else { return }

        os_unfair_lock_lock(&lock)
        let motorPtr = openedMotorPtr
        os_unfair_lock_unlock(&lock)
        guard let motorPtr else { return }

        let clampedLevel = min(Float(1.0), max(Float(0.0), level))
        guard clampedLevel > 0.0001 else { return }

        let clampedMs = max(1.0, min(1000.0, ms))
        let validTones = tones.filter { $0.hz > 1.0 && $0.amp > 0.0 }
        guard !validTones.isEmpty else { return }

        let sum = validTones.reduce(0.0) { $0 + $1.amp }
        guard sum > 1e-9 else { return }

        let normalized = validTones.map { (hz: $0.hz, amp: $0.amp / sum) }
        guard let actuationPtr = cachedOrCreateActuation(tones: normalized, ms: clampedMs) else { return }

        let nowNs = Self.monotonicUptimeNs()
        os_unfair_lock_lock(&lock)
        lastActuationNs = nowNs
        os_unfair_lock_unlock(&lock)

        _ = fnActuationActuate(actuationPtr, motorPtr, 0, clampedLevel, 0.0)
    }

    func lastActuationTimeNs() -> UInt64 {
        os_unfair_lock_lock(&lock)
        let t = lastActuationNs
        os_unfair_lock_unlock(&lock)
        return t
    }

    @discardableResult
    func registerTouchCallback(_ callback: @escaping ([TouchContact]) -> Void) -> UUID {
        let token = UUID()
        os_unfair_lock_lock(&lock)
        let needsHardwareStart = touchListeners.isEmpty
        touchListeners[token] = callback
        os_unfair_lock_unlock(&lock)

        if needsHardwareStart {
            startTouchCallbacks()
        }
        return token
    }

    func unregisterTouchCallback(_ token: UUID) {
        os_unfair_lock_lock(&lock)
        touchListeners.removeValue(forKey: token)
        let shouldStop = touchListeners.isEmpty
        os_unfair_lock_unlock(&lock)

        if shouldStop {
            stopTouchCallbacks()
        }
    }

    func unregisterAllTouchCallbacks() {
        os_unfair_lock_lock(&lock)
        touchListeners.removeAll()
        os_unfair_lock_unlock(&lock)
        stopTouchCallbacks()
    }

    func clearWaveformCache() {
        os_unfair_lock_lock(&lock)
        waveformCache.removeAll()
        waveformCacheOrder.removeAll()
        os_unfair_lock_unlock(&lock)
    }

    // MARK: - Internals

    private func setError(_ message: String) {
        os_unfair_lock_lock(&lock)
        lastErrorMessage = message
        os_unfair_lock_unlock(&lock)
    }

    private func cachedOrCreateActuation(tones: [(hz: Double, amp: Double)], ms: Double) -> UnsafeMutableRawPointer? {
        guard let fnActuationCreate else { return nil }

        let roundedMs = (ms * 2.0).rounded() / 2.0
        let toneKeys = tones.map {
            WaveformCacheKey.ToneKey(
                freqTenthsHz: Int(($0.hz * 2.0).rounded() * 5.0), // 0.5 Hz resolution
                ampPercent: Int(($0.amp * 100.0).rounded())
            )
        }
        let key = WaveformCacheKey(
            durationTenthsMs: Int((roundedMs * 10.0).rounded()),
            tones: toneKeys
        )

        os_unfair_lock_lock(&lock)
        if let existing = waveformCache[key] {
            os_unfair_lock_unlock(&lock)
            return existing.pointer
        }
        os_unfair_lock_unlock(&lock)

        // Normalize quantized amplitudes so Σ(amp_i) == 1.0 even after rounding.
        let quantizedTones: [(hz: Double, amp: Double)] = tones.map {
            let qHz = (($0.hz * 2.0).rounded()) / 2.0
            return (qHz, max(0.0, $0.amp))
        }
        let qSum = max(1e-9, quantizedTones.reduce(0.0) { $0 + $1.amp })

        let shape: [String: Any] = [
            "BaseWaveform": [
                "Type": "Gaussian",
                "Amplitude": 0.0,
                "DurationMS": roundedMs,
            ],
            "Tones": quantizedTones.map { tone in
                [
                    "Type": "Sine",
                    "Amplitude": tone.amp / qSum,
                    "DurationMS": roundedMs,
                    "DelayMS": 0.0,
                    "FrequencykHz": tone.hz / 1000.0,
                ]
            },
        ]

        guard let created = fnActuationCreate(shape as CFDictionary, 0) else { return nil }
        let cached = CachedActuation(created)

        os_unfair_lock_lock(&lock)
        if let raceExisting = waveformCache[key] {
            os_unfair_lock_unlock(&lock)
            return raceExisting.pointer
        }
        if waveformCacheOrder.count >= maxCachedWaveforms, let oldest = waveformCacheOrder.first {
            waveformCacheOrder.removeFirst()
            waveformCache.removeValue(forKey: oldest)
        }
        waveformCache[key] = cached
        waveformCacheOrder.append(key)
        os_unfair_lock_unlock(&lock)
        return cached.pointer
    }

    private func startTouchCallbacks() {
        guard let fnRegisterCallback, let fnDeviceStart else { return }
        _ = deviceList()

        os_unfair_lock_lock(&lock)
        guard let list = retainedDevices else {
            os_unfair_lock_unlock(&lock)
            return
        }
        let targetID = openedDeviceID
        var devs: [UnsafeMutableRawPointer] = []
        for i in 0..<CFArrayGetCount(list) {
            guard let raw = CFArrayGetValueAtIndex(list, i) else { continue }
            let dev = UnsafeMutableRawPointer(mutating: raw)
            if targetID != 0, let fnGetDeviceID {
                var id: UInt64 = 0
                if fnGetDeviceID(dev, &id) == 0, id == targetID {
                    devs.append(dev)
                }
            } else {
                devs.append(dev)
            }
        }
        touchActiveDevices = devs
        os_unfair_lock_unlock(&lock)

        for dev in devs {
            fnRegisterCallback(dev, mtContactFrameCallback)
            fnDeviceStart(dev, 0)
        }
    }

    private func stopTouchCallbacks() {
        os_unfair_lock_lock(&lock)
        let devs = touchActiveDevices
        touchActiveDevices = []
        os_unfair_lock_unlock(&lock)

        for dev in devs {
            fnUnregisterCallback?(dev, mtContactFrameCallback)
            fnDeviceStop?(dev)
        }
    }

    fileprivate func dispatchTouchContacts(_ contacts: [TouchContact]) {
        os_unfair_lock_lock(&lock)
        let listeners = Array(touchListeners.values)
        os_unfair_lock_unlock(&lock)
        for listener in listeners {
            listener(contacts)
        }
    }

    static func monotonicUptimeNs() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }
}

private let mtContactFrameCallback: MTContactFrameCallbackFn = { _, data, count, _, _ in
    var contacts: [TouchContact] = []
    if let data, count > 0 {
        contacts.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            let rec = data.advanced(by: i * 96)
            let id = rec.load(fromByteOffset: 12, as: Int32.self)
            let state = rec.load(fromByteOffset: 20, as: Int32.self)
            let down = (3...5).contains(state)
            let x = rec.load(fromByteOffset: 32, as: Float.self)
            let y = rec.load(fromByteOffset: 36, as: Float.self)
            let size = rec.load(fromByteOffset: 48, as: Float.self)
            let approxPressure = min(Float(1.0), max(Float(0.0), size / 2.2))
            contacts.append(
                TouchContact(
                    id: id,
                    x: x,
                    y: y,
                    size: size,
                    pressure: down ? approxPressure : 0.0,
                    down: down
                )
            )
        }
    }
    MTBridge.shared.dispatchTouchContacts(contacts)
    return 0
}
