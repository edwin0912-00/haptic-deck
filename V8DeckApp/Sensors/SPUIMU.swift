import Darwin
import Foundation
import IOKit
import IOKit.hid
import simd

// MARK: - SPUIMU (Direct non-sudo AppleSPUHIDDriver + optional ~/.v8deck/imu.sock fallback)

/// Reads Apple Silicon SPU accelerometer + gyroscope directly via IOKit HID (after waking
/// `AppleSPUHIDDriver` properties without `sudo`) and also consumes JSON lines from
/// `~/.v8deck/imu.sock` as fallback. Computes 2 Hz gravity LPF (`rollDeg`, `pitchDeg`),
/// >20 Hz HPF jerk for knocks, `|gyro|` shake, yaw integration, and anti-self-excitation lockout.
final class SPUIMU {
    struct IMUSample: Codable, Equatable {
        let ax: Double
        let ay: Double
        let az: Double
        let gx: Double
        let gy: Double
        let gz: Double
        let t: Double
    }

    struct ProcessedOutput: Equatable {
        var gravity: SIMD3<Double>
        var gyro: SIMD3<Double>
        var rollDeg: Double
        var pitchDeg: Double
        var yawDeltaDeg: Double
        var jerkHP: SIMD3<Double>
        var knockPulseSide: KnockSide?
        var shakeMagnitude: Double
        var timestamp: Double
    }

    private let stateLock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.v8deck.spu-imu", qos: .userInteractive)
    private let socketPath: String

    private var socketFD: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var reconnectTimer: DispatchSourceTimer?
    private var lineBuffer = Data()
    private var isRunning = false

    // Direct IOKit HID state (non-sudo AppleSPUHIDDriver)
    private var hidThread: Thread?
    private var hidRunLoop: CFRunLoop?
    private var directHIDActive = false
    private var latestRawAccel = SIMD3<Double>(0, 0, -1)
    private var latestRawGyro = SIMD3<Double>.zero

    // Filter state
    private var _isConnected = false
    private var gravityLP = SIMD3<Double>(0, 0, 1)
    private var hasGravityInit = false
    private var accelScaleToG: Double = 1.0
    private var prevAccel = SIMD3<Double>.zero
    private var prevHP = SIMD3<Double>.zero
    private var prevTimestamp: Double?
    private var yawIntegratedDeg: Double = 0.0
    private var lastKnockPulseTime: Double = -10.0

    // Latest snapshot
    private var latestGravity: SIMD3<Double>?
    private var latestGyro: SIMD3<Double>?
    private var latestRollDeg: Double = 0.0
    private var latestPitchDeg: Double = 0.0
    private var latestYawDeltaDeg: Double = 0.0

    /// Supplies `(lastActuationTimeNs, lidVelDegPerSec, lastTouchEdgeTimeNs)` for anti-self-excitation lockout.
    var lockoutContextProvider: (() -> (lastActuationTimeNs: UInt64, lidVel: Double, lastTouchEdgeTimeNs: UInt64))?
    var onOutput: ((ProcessedOutput) -> Void)?
    var onConnectionChange: ((Bool) -> Void)?

    init(socketPath: String = NSString(string: "~/.v8deck/imu.sock").expandingTildeInPath) {
        self.socketPath = socketPath
    }

    deinit {
        stop()
    }

    var isConnected: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isConnected
    }

    func snapshot() -> (gravity: SIMD3<Double>?, gyro: SIMD3<Double>?, rollDeg: Double, pitchDeg: Double, yawDeltaDeg: Double, connected: Bool) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (latestGravity, latestGyro, latestRollDeg, latestPitchDeg, latestYawDeltaDeg, _isConnected)
    }

    func resetYaw() {
        stateLock.lock()
        yawIntegratedDeg = 0.0
        latestYawDeltaDeg = 0.0
        stateLock.unlock()
    }

    func start() {
        stateLock.lock()
        if isRunning {
            stateLock.unlock()
            return
        }
        isRunning = true
        stateLock.unlock()

        startDirectHID()

        ioQueue.async { [weak self] in
            self?.attemptConnect()
            self?.startReconnectTimer()
        }
    }

    func stop() {
        stateLock.lock()
        isRunning = false
        let timer = reconnectTimer
        reconnectTimer = nil
        let rl = hidRunLoop
        hidRunLoop = nil
        hidThread = nil
        directHIDActive = false
        stateLock.unlock()

        if let rl {
            CFRunLoopStop(rl)
        }
        timer?.cancel()
        ioQueue.async { [weak self] in
            self?.closeSocket()
        }
    }

    func reconnectIfNeeded() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let shouldTry = self.isRunning && self.socketFD < 0
            self.stateLock.unlock()
            if shouldTry {
                self.attemptConnect()
            }
        }
    }

    /// Anti-self-excitation lockout check (CANON-HD-01 §5):
    /// Ignores knock pulses during `lastActuationTimeNs + 80 ms`, while `|lidVel| > 5°/s`,
    /// and `±50 ms` around touch down/up edges.
    static func isKnockLockedOut(
        nowNs: UInt64,
        lastActuationTimeNs: UInt64,
        lidVel: Double,
        lastTouchEdgeTimeNs: UInt64
    ) -> Bool {
        if lastActuationTimeNs > 0, nowNs >= lastActuationTimeNs, (nowNs - lastActuationTimeNs) <= 80_000_000 {
            return true
        }
        if abs(lidVel) > 5.0 {
            return true
        }
        if lastTouchEdgeTimeNs > 0 {
            let delta = nowNs >= lastTouchEdgeTimeNs ? (nowNs - lastTouchEdgeTimeNs) : (lastTouchEdgeTimeNs - nowNs)
            if delta <= 50_000_000 {
                return true
            }
        }
        return false
    }

    /// Deterministic IMU DSP & knock-pulse classifier (also used by unit tests without a live socket).
    @discardableResult
    func processSample(
        _ sample: IMUSample,
        nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds,
        lastActuationTimeNs: UInt64 = 0,
        lidVel: Double = 0.0,
        lastTouchEdgeTimeNs: UInt64 = 0
    ) -> ProcessedOutput {
        stateLock.lock()

        let rawAccel = SIMD3<Double>(sample.ax, sample.ay, sample.az)
        let gyro = SIMD3<Double>(sample.gx, sample.gy, sample.gz)

        let dt: Double
        if let prevT = prevTimestamp {
            dt = max(1e-4, min(0.25, sample.t - prevT))
        } else {
            dt = 0.01
        }
        prevTimestamp = sample.t

        // Auto-detect m/s^2 (~9.81) vs g (~1.0) on first settled frame
        if !hasGravityInit {
            let mag = simd_length(rawAccel)
            accelScaleToG = mag > 4.5 ? 9.80665 : 1.0
            gravityLP = rawAccel / accelScaleToG
            prevAccel = gravityLP
            prevHP = .zero
            hasGravityInit = true
        }

        let accelG = rawAccel / accelScaleToG

        // 2 Hz gravity low-pass filter
        let rcLP = 1.0 / (2.0 * .pi * 2.0)
        let alphaLP = dt / (rcLP + dt)
        gravityLP = gravityLP + alphaLP * (accelG - gravityLP)

        // >20 Hz high-pass filter for knock jerk impulses
        let rcHP = 1.0 / (2.0 * .pi * 20.0)
        let alphaHP = rcHP / (rcHP + dt)
        let hp = alphaHP * (prevHP + accelG - prevAccel)
        prevAccel = accelG
        prevHP = hp

        // Roll & pitch in degrees (sign-invariant around Z=±1g)
        let rollDeg = atan2(gravityLP.x, max(0.05, hypot(gravityLP.y, gravityLP.z))) * 180.0 / .pi
        let pitchDeg = atan2(gravityLP.y, max(0.05, hypot(gravityLP.x, gravityLP.z))) * 180.0 / .pi

        // Yaw integration with tiny stillness deadzone
        if abs(gyro.z) > 0.8 {
            yawIntegratedDeg += gyro.z * dt
        }

        // Knock pulse detection + anti-self-excitation lockout
        let lockedOut = Self.isKnockLockedOut(
            nowNs: nowNs,
            lastActuationTimeNs: lastActuationTimeNs,
            lidVel: lidVel,
            lastTouchEdgeTimeNs: lastTouchEdgeTimeNs
        )

        var knockSide: KnockSide?
        let hpMag = simd_length(hp)
        if !lockedOut, hpMag > 0.14, (sample.t - lastKnockPulseTime) >= 0.09 {
            let lateral = abs(hp.x)
            let frontBack = abs(hp.y)
            let vertical = abs(hp.z)
            // Distinguish lateral chassis knocks from vertical keyboard typing
            if lateral >= 0.10 && lateral >= vertical * 0.45 {
                knockSide = hp.x < 0 ? .left : .right
                lastKnockPulseTime = sample.t
            } else if frontBack >= 0.14 && frontBack >= vertical * 0.55 {
                knockSide = .center
                lastKnockPulseTime = sample.t
            }
        }

        latestGravity = gravityLP
        latestGyro = gyro
        latestRollDeg = rollDeg
        latestPitchDeg = pitchDeg
        latestYawDeltaDeg = yawIntegratedDeg

        stateLock.unlock()

        return ProcessedOutput(
            gravity: gravityLP,
            gyro: gyro,
            rollDeg: rollDeg,
            pitchDeg: pitchDeg,
            yawDeltaDeg: yawIntegratedDeg,
            jerkHP: hp,
            knockPulseSide: knockSide,
            shakeMagnitude: simd_length(gyro),
            timestamp: sample.t
        )
    }

    // MARK: - Non-blocking Unix Socket IO

    private func startReconnectTimer() {
        stateLock.lock()
        let alreadyHasTimer = reconnectTimer != nil
        stateLock.unlock()
        if alreadyHasTimer { return }

        let timer = DispatchSource.makeTimerSource(queue: ioQueue)
        timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(2), leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let shouldConnect = self.isRunning && self.socketFD < 0
            self.stateLock.unlock()
            if shouldConnect {
                self.attemptConnect()
            }
        }
        stateLock.lock()
        reconnectTimer = timer
        stateLock.unlock()
        timer.resume()
    }

    private func attemptConnect() {
        stateLock.lock()
        let active = isRunning && socketFD < 0
        stateLock.unlock()
        guard active else { return }

        guard FileManager.default.fileExists(atPath: socketPath) else { return }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            Darwin.close(fd)
            return
        }

        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                for i in 0..<pathBytes.count {
                    dst[i] = pathBytes[i]
                }
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, addrLen)
            }
        }

        if rc != 0 && errno != EINPROGRESS {
            Darwin.close(fd)
            return
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak self] in
            self?.drainSocket(fd: fd)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }

        stateLock.lock()
        socketFD = fd
        readSource = source
        lineBuffer.removeAll(keepingCapacity: true)
        hasGravityInit = false
        prevTimestamp = nil
        _isConnected = true
        stateLock.unlock()

        source.resume()
        onConnectionChange?(true)
    }

    private func closeSocket() {
        stateLock.lock()
        let source = readSource
        readSource = nil
        let fd = socketFD
        socketFD = -1
        let wasConnected = _isConnected
        _isConnected = false
        latestGravity = nil
        latestGyro = nil
        hasGravityInit = false
        prevTimestamp = nil
        stateLock.unlock()

        if let source {
            source.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
        }

        if wasConnected {
            onConnectionChange?(false)
        }
    }

    private func drainSocket(fd: Int32) {
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                lineBuffer.append(contentsOf: chunk[0..<n])
                consumeBufferedLines()
            } else if n == 0 {
                closeSocket()
                return
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }
                closeSocket()
                return
            }
        }
    }

    private func consumeBufferedLines() {
        let newline: UInt8 = 0x0A
        let decoder = JSONDecoder()

        while let idx = lineBuffer.firstIndex(of: newline) {
            let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<idx)
            lineBuffer.removeSubrange(lineBuffer.startIndex...idx)
            guard !lineData.isEmpty, let sample = try? decoder.decode(IMUSample.self, from: lineData) else {
                continue
            }
            let ctx: (lastActuationTimeNs: UInt64, lidVel: Double, lastTouchEdgeTimeNs: UInt64) =
                lockoutContextProvider?() ?? (0, 0.0, 0)
            let nowNs = DispatchTime.now().uptimeNanoseconds
            let output = processSample(
                sample,
                nowNs: nowNs,
                lastActuationTimeNs: ctx.lastActuationTimeNs,
                lidVel: ctx.lidVel,
                lastTouchEdgeTimeNs: ctx.lastTouchEdgeTimeNs
            )
            onOutput?(output)
        }
    }

    // MARK: - Direct Non-Sudo AppleSPUHIDDriver Stream

    private final class HIDBox {
        weak var owner: SPUIMU?
        let isAccel: Bool
        init(owner: SPUIMU, isAccel: Bool) {
            self.owner = owner
            self.isAccel = isAccel
        }
    }

    private func startDirectHID() {
        let t = Thread { [weak self] in
            guard let self else { return }
            self.runDirectHIDLoop()
        }
        t.name = "com.v8deck.spu-imu-hid"
        t.qualityOfService = .userInteractive
        stateLock.lock()
        hidThread = t
        stateLock.unlock()
        t.start()
    }

    private func runDirectHIDLoop() {
        var iter: io_iterator_t = 0
        if let matching = IOServiceMatching("AppleSPUHIDDriver"),
           IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS {
            let props: [String: Any] = [
                "SensorPropertyReportingState": 1,
                "SensorPropertyPowerState": 1,
                "ReportInterval": 20_000,
            ]
            while case let svc = IOIteratorNext(iter), svc != 0 {
                _ = IORegistryEntrySetCFProperties(svc, props as CFDictionary)
                IOObjectRelease(svc)
            }
            IOObjectRelease(iter)
        }

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDVendorIDKey as String: 0x05AC,
            kIOHIDProductIDKey as String: 0x8104,
            kIOHIDPrimaryUsagePageKey as String: 0xFF00,
        ]
        IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)
        guard let rl = CFRunLoopGetCurrent() else { return }
        IOHIDManagerScheduleWithRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)

        guard IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess,
              let devices = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>,
              !devices.isEmpty else {
            IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            return
        }

        var reportPtrs: [UnsafeMutablePointer<UInt8>] = []
        var boxes: [HIDBox] = []
        for dev in devices {
            let usage = (IOHIDDeviceGetProperty(dev, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? 0
            guard usage == 3 || usage == 9 else { continue }
            let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
            ptr.initialize(repeating: 0, count: 64)
            reportPtrs.append(ptr)
            let box = HIDBox(owner: self, isAccel: usage == 3)
            boxes.append(box)
            IOHIDDeviceRegisterInputReportCallback(dev, ptr, 64, { ctx, _, _, _, _, report, len in
                guard let ctx, len >= 16 else { return }
                let b = Unmanaged<HIDBox>.fromOpaque(ctx).takeUnretainedValue()
                guard let owner = b.owner else { return }
                let off = len >= 22 ? 6 : 4
                let x = Double(report.advanced(by: off).withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }) / 65536.0
                let y = Double(report.advanced(by: off + 4).withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }) / 65536.0
                let z = Double(report.advanced(by: off + 8).withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }) / 65536.0
                owner.handleDirectHIDVector(isAccel: b.isAccel, x: x, y: y, z: z)
            }, Unmanaged.passUnretained(box).toOpaque())
        }

        if boxes.isEmpty {
            IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            for p in reportPtrs { p.deinitialize(count: 64); p.deallocate() }
            return
        }

        stateLock.lock()
        let keepRunning = isRunning
        if keepRunning { hidRunLoop = rl }
        stateLock.unlock()

        if keepRunning {
            CFRunLoopRun()
        }

        withExtendedLifetime(boxes) {}
        IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        for p in reportPtrs { p.deinitialize(count: 64); p.deallocate() }
    }

    private func handleDirectHIDVector(isAccel: Bool, x: Double, y: Double, z: Double) {
        stateLock.lock()
        guard isRunning else {
            stateLock.unlock()
            return
        }
        let becameConnected = !_isConnected
        _isConnected = true
        directHIDActive = true
        if isAccel {
            latestRawAccel = SIMD3<Double>(x, y, z)
        } else {
            latestRawGyro = SIMD3<Double>(x, y, z)
        }
        let acc = latestRawAccel
        let gyr = latestRawGyro
        stateLock.unlock()

        if becameConnected {
            onConnectionChange?(true)
        }
        guard isAccel else { return }

        let nowSec = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
        let sample = IMUSample(ax: acc.x, ay: acc.y, az: acc.z, gx: gyr.x, gy: gyr.y, gz: gyr.z, t: nowSec)
        let ctx: (lastActuationTimeNs: UInt64, lidVel: Double, lastTouchEdgeTimeNs: UInt64) =
            lockoutContextProvider?() ?? (0, 0.0, 0)
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let output = processSample(
            sample,
            nowNs: nowNs,
            lastActuationTimeNs: ctx.lastActuationTimeNs,
            lidVel: ctx.lidVel,
            lastTouchEdgeTimeNs: ctx.lastTouchEdgeTimeNs
        )
        onOutput?(output)
    }
}
