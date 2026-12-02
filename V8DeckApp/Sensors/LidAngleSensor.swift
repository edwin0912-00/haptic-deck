import Foundation
import IOKit.hid

// MARK: - LidAngleSensor (Apple HID 0x05AC:0x8104, UsagePage 0x0020, Usage 0x008A)

/// Reads the MacBook lid hinge angle via `IOHIDManager` feature report ID `1` at 50 Hz,
/// computes EMA angular velocity (`lidVel`), and derives spring-return lever gas, fixed throttle gas,
/// starter cord snap, and lid nod triggers without requiring elevated privileges.
final class LidAngleSensor {
    struct SampleOutput: Equatable {
        var angleDeg: Double
        var lidVel: Double
        var springGas: Double
        var fixedGas: Double
        var triggeredSnap: Bool
        var triggeredNod: Bool
    }

    private static let vendorID = 0x05AC
    private static let productID = 0x8104
    private static let usagePage = 0x0020
    private static let usage = 0x008A

    private let stateLock = NSLock()
    private let pollQueue = DispatchQueue(label: "com.v8deck.lid-angle", qos: .userInteractive)

    private var hidManager: IOHIDManager?
    private var hidDevice: IOHIDDevice?
    private var pollTimer: DispatchSourceTimer?
    private var consecutiveReadErrors = 0

    // Kinematic state
    private var _isConnected = false
    private var _angleDeg: Double?
    private var _lidVel: Double = 0.0
    private var _springGas: Double = 0.0
    private var _fixedGas: Double = 0.0
    private var _zeroAngleDeg: Double = 105.0
    private var _hasZeroAngle = false
    private var _throttleSensitivity: Double = 1.0

    private var lastSampleTimestamp: Double?
    private var lastSampleAngle: Double?
    private var angleHistory: [(timestamp: Double, angle: Double)] = []
    private var lastSpringMotionTime: Double = 0.0
    private var lastSnapEmitTime: Double = -10.0

    // Nod detection state (2 reversals of 3–10° within 1.2s)
    private var nodExtremeAngle: Double?
    private var nodDirection: Int = 0
    private var nodReversals: [Double] = []
    private var lastNodEmitTime: Double = -10.0

    var onSample: ((SampleOutput) -> Void)?
    var onConnectionChange: ((Bool) -> Void)?

    deinit {
        stop()
    }

    var isConnected: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isConnected
    }

    var zeroAngleDeg: Double {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _zeroAngleDeg
    }

    var throttleSensitivity: Double {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _throttleSensitivity
        }
        set {
            stateLock.lock()
            _throttleSensitivity = max(0.2, min(4.0, newValue))
            stateLock.unlock()
        }
    }

    func snapshot() -> (angleDeg: Double?, lidVel: Double, springGas: Double, fixedGas: Double, connected: Bool) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (_angleDeg, _lidVel, _springGas, _fixedGas, _isConnected)
    }

    /// Captures the current lid angle as `θ₀` for fixed throttle mode.
    func captureZero() {
        stateLock.lock()
        if let current = _angleDeg {
            _zeroAngleDeg = current
            _hasZeroAngle = true
            _fixedGas = 0.0
        }
        stateLock.unlock()
    }

    func gas(for mode: LidControlMode) -> Double {
        stateLock.lock()
        defer { stateLock.unlock() }
        switch mode {
        case .off:
            return 0.0
        case .springLever:
            return _springGas
        case .fixedThrottle:
            return _fixedGas
        case .starterCord:
            return 0.0
        }
    }

    @discardableResult
    func start() -> Bool {
        stop()

        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDVendorIDKey: Self.vendorID,
            kIOHIDProductIDKey: Self.productID,
            kIOHIDDeviceUsagePageKey: Self.usagePage,
            kIOHIDDeviceUsageKey: Self.usage,
        ]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let sensor = Unmanaged<LidAngleSensor>.fromOpaque(ctx).takeUnretainedValue()
            sensor.handleDeviceMatched(device)
        }, context)

        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let sensor = Unmanaged<LidAngleSensor>.fromOpaque(ctx).takeUnretainedValue()
            sensor.handleDeviceRemoved(device)
        }, context)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let openStatus = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

        stateLock.lock()
        hidManager = manager
        stateLock.unlock()

        if openStatus != kIOReturnSuccess {
            return false
        }

        if let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, let first = devices.first {
            handleDeviceMatched(first)
        }

        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            self?.pollOnce()
        }
        stateLock.lock()
        pollTimer = timer
        stateLock.unlock()
        timer.resume()

        return true
    }

    func stop() {
        stateLock.lock()
        let timer = pollTimer
        pollTimer = nil
        let manager = hidManager
        hidManager = nil
        hidDevice = nil
        _isConnected = false
        _lidVel = 0.0
        _springGas = 0.0
        stateLock.unlock()

        timer?.cancel()
        if let manager {
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }

    /// Re-probes HID devices after system wake (`NSWorkspace.didWakeNotification`).
    func handleWake() {
        stateLock.lock()
        consecutiveReadErrors = 0
        let manager = hidManager
        stateLock.unlock()

        guard let manager else { return }
        if let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, let first = devices.first {
            handleDeviceMatched(first)
        }
    }

    private func handleDeviceMatched(_ device: IOHIDDevice) {
        stateLock.lock()
        hidDevice = device
        consecutiveReadErrors = 0
        let changed = !_isConnected
        _isConnected = true
        stateLock.unlock()
        if changed {
            onConnectionChange?(true)
        }
    }

    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        stateLock.lock()
        let matches = hidDevice == nil || CFEqual(hidDevice!, device)
        var changed = false
        if matches {
            hidDevice = nil
            changed = _isConnected
            _isConnected = false
            _lidVel = 0.0
            _springGas = 0.0
        }
        stateLock.unlock()
        if changed {
            onConnectionChange?(false)
        }
    }

    private func pollOnce() {
        stateLock.lock()
        let device = hidDevice
        stateLock.unlock()

        guard let device else { return }

        var report = [UInt8](repeating: 0, count: 8)
        var length: CFIndex = report.count
        let kr = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &report, &length)

        guard kr == kIOReturnSuccess, length >= 3 else {
            stateLock.lock()
            consecutiveReadErrors += 1
            let shouldDrop = consecutiveReadErrors >= 15 && _isConnected
            if shouldDrop {
                _isConnected = false
                _lidVel = 0.0
                _springGas = 0.0
            }
            stateLock.unlock()
            if shouldDrop {
                onConnectionChange?(false)
            }
            return
        }

        let rawAngle = Double(Int(report[1]) | (Int(report[2]) << 8))
        guard rawAngle >= 0.0, rawAngle <= 360.0 else { return }

        let nowSec = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
        let output = processSample(angleDeg: rawAngle, timestamp: nowSec)
        onSample?(output)
    }

    /// Deterministic sample processor (exposed for unit tests and live 50 Hz HID polling).
    @discardableResult
    func processSample(angleDeg: Double, timestamp: Double) -> SampleOutput {
        stateLock.lock()
        consecutiveReadErrors = 0
        if !_isConnected {
            _isConnected = true
        }
        if !_hasZeroAngle {
            _zeroAngleDeg = angleDeg
            _hasZeroAngle = true
        }

        // 1. EMA angular velocity (°/s)
        var vel = _lidVel
        var rawVel = 0.0
        if let prevT = lastSampleTimestamp, let prevA = lastSampleAngle {
            let dt = max(1e-4, timestamp - prevT)
            rawVel = (angleDeg - prevA) / dt
            let alpha = min(1.0, max(0.05, dt / (0.045 + dt)))
            vel = vel + alpha * (rawVel - vel)
        } else {
            vel = 0.0
        }
        lastSampleTimestamp = timestamp
        lastSampleAngle = angleDeg
        _angleDeg = angleDeg
        _lidVel = vel

        // 2. Spring-return lever: dAngle/dt over 120 ms -> gas ∈ [0, 1], returning to 0 after 150 ms stationary
        angleHistory.append((timestamp, angleDeg))
        angleHistory.removeAll { timestamp - $0.timestamp > 0.35 }

        let targetRefTime = timestamp - 0.120
        let refSample = angleHistory.min(by: { abs($0.timestamp - targetRefTime) < abs($1.timestamp - targetRefTime) })
            ?? (timestamp, angleDeg)
        let windowDt = timestamp - refSample.timestamp
        let dAngleDt = windowDt > 0.01 ? (angleDeg - refSample.angle) / windowDt : vel

        if abs(rawVel) > 3.5 {
            lastSpringMotionTime = timestamp
        }

        let stationaryFor = timestamp - lastSpringMotionTime
        let springGas: Double
        if angleDeg < 5.0 || stationaryFor >= 0.150 {
            springGas = 0.0
        } else if dAngleDt > 3.0 {
            let target = min(1.0, max(0.0, (dAngleDt - 3.0) / 72.0))
            springGas = _springGas + 0.45 * (target - _springGas)
        } else {
            springGas = max(0.0, _springGas * 0.72)
        }
        _springGas = springGas

        // 3. Fixed throttle: gas = clamp(s * (θ - θ₀) / 25°, 0, 1) with 2° deadband
        let deltaFromZero = angleDeg - _zeroAngleDeg
        let fixedGas: Double
        if deltaFromZero > 2.0 {
            fixedGas = min(1.0, max(0.0, _throttleSensitivity * (deltaFromZero - 2.0) / 25.0))
        } else {
            fixedGas = 0.0
        }
        _fixedGas = fixedGas

        // 4. Starter cord: fast yank |lidVel| > 110°/s triggers lidSnap
        var triggeredSnap = false
        if abs(vel) > 110.0, (timestamp - lastSnapEmitTime) >= 0.45 {
            lastSnapEmitTime = timestamp
            triggeredSnap = true
        }

        // 5. Nod: 2 reversals of 3–10° within 1.2s triggers lidNod
        var triggeredNod = false
        if let extreme = nodExtremeAngle {
            let diff = angleDeg - extreme
            if nodDirection == 0 {
                if abs(diff) >= 3.0 {
                    nodDirection = diff > 0 ? 1 : -1
                    nodExtremeAngle = angleDeg
                }
            } else if nodDirection > 0 {
                if angleDeg >= extreme {
                    nodExtremeAngle = angleDeg
                } else if (extreme - angleDeg) >= 3.0 {
                    let swing = extreme - angleDeg
                    if swing <= 10.0 {
                        nodReversals.append(timestamp)
                    } else {
                        nodReversals.removeAll()
                    }
                    nodDirection = -1
                    nodExtremeAngle = angleDeg
                }
            } else {
                if angleDeg <= extreme {
                    nodExtremeAngle = angleDeg
                } else if (angleDeg - extreme) >= 3.0 {
                    let swing = angleDeg - extreme
                    if swing <= 10.0 {
                        nodReversals.append(timestamp)
                    } else {
                        nodReversals.removeAll()
                    }
                    nodDirection = 1
                    nodExtremeAngle = angleDeg
                }
            }
        } else {
            nodExtremeAngle = angleDeg
        }

        nodReversals.removeAll { timestamp - $0 > 1.2 }
        if nodReversals.count >= 2, (timestamp - lastNodEmitTime) >= 1.0 {
            triggeredNod = true
            lastNodEmitTime = timestamp
            nodReversals.removeAll()
        }

        stateLock.unlock()

        return SampleOutput(
            angleDeg: angleDeg,
            lidVel: vel,
            springGas: springGas,
            fixedGas: fixedGas,
            triggeredSnap: triggeredSnap,
            triggeredNod: triggeredNod
        )
    }
}
