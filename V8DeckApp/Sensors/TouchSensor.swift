import Darwin
import Foundation

// MARK: - TouchSensor (MultitouchSupport + AppKit Force Touch Pressure)

/// Multi-contact trackpad sensor using `MultitouchSupport.framework` (`MTRegisterContactFrameCallback`)
/// blended smoothly with AppKit Force Touch pressure (`NSEvent.pressure`).
///
/// NOTE (CANON-HD-01): Actuator calls live solely in `MTBridge.swift`.
final class TouchSensor {
    private typealias MTCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias MTGetIDFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt64>) -> Int32
    private typealias MTIsBuiltInFn = @convention(c) (UnsafeMutableRawPointer) -> Bool
    private typealias MTFrameCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias MTRegisterCallbackFn = @convention(c) (UnsafeMutableRawPointer, MTFrameCallback) -> Void
    private typealias MTUnregisterCallbackFn = @convention(c) (UnsafeMutableRawPointer, MTFrameCallback) -> Void
    private typealias MTDeviceStartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
    private typealias MTDeviceStopFn = @convention(c) (UnsafeMutableRawPointer) -> Void

    private enum Loader {
        static let handle = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)

        static func sym<T>(_ name: String, _ type: T.Type) -> T? {
            guard let handle, let ptr = dlsym(handle, name) else { return nil }
            return unsafeBitCast(ptr, to: type)
        }

        static let createList = sym("MTDeviceCreateList", MTCreateListFn.self)
        static let getID = sym("MTDeviceGetDeviceID", MTGetIDFn.self)
        static let isBuiltIn = sym("MTDeviceIsBuiltIn", MTIsBuiltInFn.self)
        static let registerCallback = sym("MTRegisterContactFrameCallback", MTRegisterCallbackFn.self)
        static let unregisterCallback = sym("MTUnregisterContactFrameCallback", MTUnregisterCallbackFn.self)
        static let deviceStart = sym("MTDeviceStart", MTDeviceStartFn.self)
        static let deviceStop = sym("MTDeviceStop", MTDeviceStopFn.self)
    }

    private final class WeakListener {
        weak var value: TouchSensor?
        init(_ value: TouchSensor) { self.value = value }
    }

    private static var registryLock = os_unfair_lock()
    private static var listeners: [ObjectIdentifier: WeakListener] = [:]

    private static let frameCallback: MTFrameCallback = { _, data, count, _, _ in
        var parsed: [(id: Int32, x: Float, y: Float, size: Float)] = []
        if let data, count > 0 {
            let n = Int(count)
            parsed.reserveCapacity(n)
            for i in 0..<n {
                let rec = data.advanced(by: i * 96)
                let pathID = rec.load(fromByteOffset: 16, as: Int32.self)
                let state = rec.load(fromByteOffset: 20, as: Int32.self)
                guard (3...5).contains(state) else { continue }
                let x = rec.load(fromByteOffset: 32, as: Float.self)
                let y = rec.load(fromByteOffset: 36, as: Float.self)
                let size = rec.load(fromByteOffset: 48, as: Float.self)
                parsed.append((id: pathID, x: x, y: y, size: size))
            }
        }

        os_unfair_lock_lock(&registryLock)
        let active = listeners.values.compactMap { $0.value }
        listeners = listeners.filter { $0.value.value != nil }
        os_unfair_lock_unlock(&registryLock)

        let nowNs = DispatchTime.now().uptimeNanoseconds
        for sensor in active {
            sensor.handleRawContacts(parsed, nowNs: nowNs)
        }
        return 0
    }

    private var stateLock = os_unfair_lock()
    private var retainedDeviceList: CFArray?
    private var startedDevices: [UnsafeMutableRawPointer] = []
    private var rawContacts: [(id: Int32, x: Float, y: Float, size: Float)] = []
    private var currentContacts: [TouchContact] = []
    private var appKitPressure: Double = 0.0
    private var appKitStage: Int = 0
    private var appKitTimestampNs: UInt64 = 0
    private var _lastTouchEdgeTimeNs: UInt64 = 0
    private var _isConnected: Bool = false
    private var previousTouchCount: Int = 0
    private let preferredDeviceID: UInt64?

    var onUpdate: (([TouchContact], Double) -> Void)?

    init(preferredDeviceID: UInt64? = nil) {
        self.preferredDeviceID = preferredDeviceID
    }

    deinit {
        stop()
    }

    var isConnected: Bool {
        os_unfair_lock_lock(&stateLock)
        defer { os_unfair_lock_unlock(&stateLock) }
        return _isConnected
    }

    var lastTouchEdgeTimeNs: UInt64 {
        os_unfair_lock_lock(&stateLock)
        defer { os_unfair_lock_unlock(&stateLock) }
        return _lastTouchEdgeTimeNs
    }

    func snapshot() -> (contacts: [TouchContact], maxPressure: Double, connected: Bool, lastEdgeNs: UInt64) {
        os_unfair_lock_lock(&stateLock)
        defer { os_unfair_lock_unlock(&stateLock) }
        let ak = activeAppKitPressureLocked(nowNs: DispatchTime.now().uptimeNanoseconds)
        let maxP = max(ak, currentContacts.map { Double($0.pressure) }.max() ?? 0.0)
        return (currentContacts, maxP, _isConnected, _lastTouchEdgeTimeNs)
    }

    @discardableResult
    func start() -> Bool {
        stop()

        guard let createList = Loader.createList,
              let registerCallback = Loader.registerCallback,
              let deviceStart = Loader.deviceStart else {
            return false
        }

        // Safely retain CFArray once via takeRetainedValue() and hold for device lifetime.
        guard let list = createList()?.takeRetainedValue() else {
            return false
        }

        let total = CFArrayGetCount(list)
        var targets: [UnsafeMutableRawPointer] = []
        for i in 0..<total {
            guard let raw = CFArrayGetValueAtIndex(list, i) else { continue }
            let dev = UnsafeMutableRawPointer(mutating: raw)
            if let preferredDeviceID, let getID = Loader.getID {
                var id: UInt64 = 0
                if getID(dev, &id) != 0 || id != preferredDeviceID {
                    continue
                }
            }
            targets.append(dev)
        }

        guard !targets.isEmpty else {
            return false
        }

        os_unfair_lock_lock(&Self.registryLock)
        Self.listeners[ObjectIdentifier(self)] = WeakListener(self)
        os_unfair_lock_unlock(&Self.registryLock)

        for dev in targets {
            registerCallback(dev, Self.frameCallback)
            deviceStart(dev, 0)
        }

        os_unfair_lock_lock(&stateLock)
        retainedDeviceList = list
        startedDevices = targets
        _isConnected = true
        os_unfair_lock_unlock(&stateLock)
        return true
    }

    func stop() {
        os_unfair_lock_lock(&Self.registryLock)
        Self.listeners.removeValue(forKey: ObjectIdentifier(self))
        os_unfair_lock_unlock(&Self.registryLock)

        os_unfair_lock_lock(&stateLock)
        let devices = startedDevices
        startedDevices = []
        retainedDeviceList = nil
        rawContacts = []
        currentContacts = []
        _isConnected = false
        previousTouchCount = 0
        os_unfair_lock_unlock(&stateLock)

        for dev in devices {
            Loader.unregisterCallback?(dev, Self.frameCallback)
            Loader.deviceStop?(dev)
        }
    }

    /// Updates AppKit Force Touch pressure (`NSEvent.pressure` and `NSEvent.stage`) so pressing
    /// hard inside the app window or popover blends true Force Touch pressure (`0...1`) with contact `size`.
    func updateAppKitPressure(_ pressure: Double, stage: Int) {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let clamped = max(0.0, min(1.0, pressure))
        let normalized: Double
        if stage >= 2 {
            normalized = max(clamped, 0.70 + 0.30 * clamped)
        } else if stage == 1 {
            normalized = max(clamped, 0.28 + 0.40 * clamped)
        } else {
            normalized = clamped > 0.01 ? clamped * 0.35 : 0.0
        }

        let callback: (([TouchContact], Double) -> Void)?
        let contactsOut: [TouchContact]
        let maxPressureOut: Double

        os_unfair_lock_lock(&stateLock)
        appKitPressure = normalized
        appKitStage = stage
        appKitTimestampNs = normalized > 0 ? nowNs : 0
        (contactsOut, maxPressureOut) = recomputeContactsLocked(nowNs: nowNs)
        callback = onUpdate
        os_unfair_lock_unlock(&stateLock)

        callback?(contactsOut, maxPressureOut)
    }

    /// Smoothly converts MultitouchSupport contact `size` into a `[0, 1]` pressure estimate.
    static func pressureFromContactSize(_ size: Float) -> Double {
        guard size.isFinite, size > 0 else { return 0.0 }
        let normalized = (Double(size) - 0.35) / 2.25
        return max(0.05, min(1.0, normalized))
    }

    /// Blends contact size estimate with AppKit Force Touch pressure into `[0, 1]`.
    static func blendPressure(size: Float, appKitPressure: Double) -> Double {
        let sizeEst = pressureFromContactSize(size)
        guard appKitPressure > 0.01 else { return sizeEst }
        let blended = 0.75 * appKitPressure + 0.25 * sizeEst
        return max(appKitPressure, min(1.0, blended))
    }

    private func handleRawContacts(_ parsed: [(id: Int32, x: Float, y: Float, size: Float)], nowNs: UInt64) {
        let callback: (([TouchContact], Double) -> Void)?
        let contactsOut: [TouchContact]
        let maxPressureOut: Double

        os_unfair_lock_lock(&stateLock)
        rawContacts = parsed
        let count = parsed.count
        if (previousTouchCount == 0 && count > 0) || (previousTouchCount > 0 && count == 0) {
            _lastTouchEdgeTimeNs = nowNs
        }
        previousTouchCount = count
        if count == 0 && appKitStage == 0 {
            appKitPressure = 0.0
            appKitTimestampNs = 0
        }
        (contactsOut, maxPressureOut) = recomputeContactsLocked(nowNs: nowNs)
        callback = onUpdate
        os_unfair_lock_unlock(&stateLock)

        callback?(contactsOut, maxPressureOut)
    }

    private func activeAppKitPressureLocked(nowNs: UInt64) -> Double {
        guard appKitPressure > 0, appKitTimestampNs > 0 else { return 0.0 }
        // Expire stale AppKit pressure if no contacts are down and no AppKit event arrived in 600 ms.
        if rawContacts.isEmpty && nowNs > appKitTimestampNs && (nowNs - appKitTimestampNs) > 600_000_000 {
            return 0.0
        }
        return appKitPressure
    }

    private func recomputeContactsLocked(nowNs: UInt64) -> ([TouchContact], Double) {
        let ak = activeAppKitPressureLocked(nowNs: nowNs)
        var maxP = ak
        let built: [TouchContact] = rawContacts.map { raw in
            let p = Self.blendPressure(size: raw.size, appKitPressure: ak)
            if p > maxP { maxP = p }
            return TouchContact(
                id: raw.id,
                x: raw.x,
                y: raw.y,
                size: raw.size,
                pressure: Float(p),
                down: true
            )
        }
        currentContacts = built
        return (built, maxP)
    }
}
