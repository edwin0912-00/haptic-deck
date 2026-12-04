import AppKit
import CoreAudio
import Foundation
import IOKit.ps

// MARK: - SensorHub (Coordinates Touch, LidAngle, SPUIMU, Power, Thermal, Sleep/Wake & Mic)

/// Central sensor coordinator exposing the latest `SensorFrame`, broadcasting `SensorEvent`s
/// to `EngineMode`, `CompanionMode`, and `BotLab`, and providing deterministic UI/test simulation hooks.
final class SensorHub: ObservableObject {
    @Published private(set) var latestFrame = SensorFrame()
    @Published private(set) var lastEvent: SensorEvent?
    @Published private(set) var recentEvents: [SensorEvent] = []
    @Published private(set) var isAsleep: Bool = false
    @Published var lidControlMode: LidControlMode = .off

    let touchSensor: TouchSensor
    let lidSensor: LidAngleSensor
    let spuIMU: SPUIMU
    let recognizers = SensorRecognizers()

    weak var activeMotorLease: MotorLeaseHandling?

    private let stateLock = NSLock()
    private var _currentFrame = SensorFrame()
    private var eventHandlers: [UUID: (SensorEvent) -> Void] = [:]
    private var eventContinuations: [UUID: AsyncStream<SensorEvent>.Continuation] = [:]

    private var frameTimer: DispatchSourceTimer?
    private var systemTimer: DispatchSourceTimer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var thermalObserver: NSObjectProtocol?
    private var started = false

    // Cached system telemetry
    private var lastBatteryPercent: Int = 100
    private var lastOnACPower: Bool = true
    private var lastThermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    private var lastMicActive: Bool = false

    // Simulation pressure override
    private var simulatedTouch: TouchContact?
    private var simulatedPressure: Double = 0.0

    init(
        touchSensor: TouchSensor = TouchSensor(),
        lidSensor: LidAngleSensor = LidAngleSensor(),
        spuIMU: SPUIMU = SPUIMU()
    ) {
        self.touchSensor = touchSensor
        self.lidSensor = lidSensor
        self.spuIMU = spuIMU
        wireSensors()
    }

    deinit {
        stop()
    }

    var isClamshellClosed: Bool {
        guard let lid = currentFrame().lidDeg else { return false }
        return lid < 5.0
    }

    var lidGas: Double {
        lidSensor.gas(for: lidControlMode)
    }

    func currentFrame() -> SensorFrame {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _currentFrame
    }

    func captureLidZero() {
        lidSensor.captureZero()
    }

    func start() {
        stateLock.lock()
        if started {
            stateLock.unlock()
            return
        }
        started = true
        stateLock.unlock()

        _ = touchSensor.start()
        _ = lidSensor.start()
        spuIMU.start()

        pollSystemTelemetry(emitChanges: false)
        registerSystemNotifications()

        // 50 Hz frame synthesis & recognizer tick
        let fTimer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.v8deck.sensorhub.frame", qos: .userInteractive))
        fTimer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(3))
        fTimer.setEventHandler { [weak self] in
            self?.tickFrame()
        }
        fTimer.resume()

        // 1 Hz power & microphone probe
        let sTimer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.v8deck.sensorhub.system", qos: .utility))
        sTimer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(150))
        sTimer.setEventHandler { [weak self] in
            self?.pollSystemTelemetry(emitChanges: true)
        }
        sTimer.resume()

        stateLock.lock()
        frameTimer = fTimer
        systemTimer = sTimer
        stateLock.unlock()
    }

    func stop() {
        stateLock.lock()
        started = false
        let fTimer = frameTimer
        frameTimer = nil
        let sTimer = systemTimer
        systemTimer = nil
        let wsObs = workspaceObservers
        workspaceObservers.removeAll()
        let thObs = thermalObserver
        thermalObserver = nil
        stateLock.unlock()

        fTimer?.cancel()
        sTimer?.cancel()
        for obs in wsObs {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let thObs {
            NotificationCenter.default.removeObserver(thObs)
        }

        touchSensor.stop()
        lidSensor.stop()
        spuIMU.stop()
    }

    // MARK: - Event Subscriptions & Streams

    @discardableResult
    func addEventHandler(_ handler: @escaping (SensorEvent) -> Void) -> UUID {
        let id = UUID()
        stateLock.lock()
        eventHandlers[id] = handler
        stateLock.unlock()
        return id
    }

    func removeEventHandler(_ id: UUID) {
        stateLock.lock()
        eventHandlers.removeValue(forKey: id)
        stateLock.unlock()
    }

    func eventStream() -> AsyncStream<SensorEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            stateLock.lock()
            eventContinuations[id] = continuation
            stateLock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.stateLock.lock()
                self.eventContinuations.removeValue(forKey: id)
                self.stateLock.unlock()
            }
        }
    }

    // MARK: - AppKit & Simulation Bridges

    func updateAppKitPressure(_ pressure: Double, stage: Int) {
        touchSensor.updateAppKitPressure(pressure, stage: stage)
        tickFrame()
    }

    func simulateEvent(_ event: SensorEvent) {
        broadcastEvents([event])
    }

    func simulatePressure(_ pressure: Double, x: Float = 0.5, y: Float = 0.5, down: Bool = true) {
        let clamped = max(0.0, min(1.0, pressure))
        stateLock.lock()
        if down && clamped > 0.001 {
            simulatedTouch = TouchContact(id: 999, x: x, y: y, size: Float(0.4 + clamped * 2.2), pressure: Float(clamped), down: true)
            simulatedPressure = clamped
        } else {
            simulatedTouch = nil
            simulatedPressure = 0.0
        }
        stateLock.unlock()
        tickFrame()
    }

    func simulateFrame(_ frame: SensorFrame) {
        stateLock.lock()
        _currentFrame = frame
        stateLock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.latestFrame = frame
        }
        let events = recognizers.process(frame: frame)
        if !events.isEmpty {
            broadcastEvents(events)
        }
    }

    // MARK: - Wiring & Tick

    private func wireSensors() {
        spuIMU.lockoutContextProvider = { [weak self] in
            guard let self else { return (0, 0.0, 0) }
            let leaseNs = self.activeMotorLease?.lastActuationTimeNs() ?? 0
            let actNs = leaseNs > 0 ? leaseNs : MTBridge.shared.lastActuationTimeNs()
            let lidVel = self.lidSensor.snapshot().lidVel
            let touchEdgeNs = self.touchSensor.lastTouchEdgeTimeNs
            return (actNs, lidVel, touchEdgeNs)
        }

        spuIMU.onOutput = { [weak self] output in
            guard let self else { return }
            if let side = output.knockPulseSide {
                let lidVel = self.lidSensor.snapshot().lidVel
                self.recognizers.recordKnockPulse(side: side, at: output.timestamp, lidVel: lidVel)
            }
        }

        touchSensor.onUpdate = { [weak self] _, _ in
            self?.tickFrame()
        }
    }

    private func tickFrame() {
        let touchSnap = touchSensor.snapshot()
        let lidSnap = lidSensor.snapshot()
        let imuSnap = spuIMU.snapshot()

        stateLock.lock()
        var touches = touchSnap.contacts
        var maxPressure = touchSnap.maxPressure
        if let sim = simulatedTouch {
            touches.append(sim)
            maxPressure = max(maxPressure, simulatedPressure)
        }
        let bat = lastBatteryPercent
        let ac = lastOnACPower
        let therm = lastThermalState
        let mic = lastMicActive
        stateLock.unlock()

        let nowSec = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
        let frame = SensorFrame(
            touches: touches,
            maxPressure: maxPressure,
            lidDeg: lidSnap.angleDeg,
            lidVel: lidSnap.lidVel,
            gravity: imuSnap.gravity,
            gyro: imuSnap.gyro,
            rollDeg: imuSnap.rollDeg,
            pitchDeg: imuSnap.pitchDeg,
            yawDeltaDeg: imuSnap.yawDeltaDeg,
            batteryPercent: bat,
            onACPower: ac,
            thermalState: therm,
            micActive: mic,
            imuConnected: imuSnap.connected,
            lidConnected: lidSnap.connected,
            touchConnected: touchSnap.connected,
            timestamp: nowSec
        )

        let events = recognizers.process(frame: frame)

        stateLock.lock()
        _currentFrame = frame
        stateLock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.latestFrame = frame
        }

        if !events.isEmpty {
            broadcastEvents(events)
        }
    }

    private func broadcastEvents(_ events: [SensorEvent]) {
        stateLock.lock()
        let handlers = Array(eventHandlers.values)
        let streams = Array(eventContinuations.values)
        stateLock.unlock()

        for ev in events {
            for handler in handlers {
                handler(ev)
            }
            for cont in streams {
                cont.yield(ev)
            }
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lastEvent = events.last
            self.recentEvents.append(contentsOf: events)
            if self.recentEvents.count > 24 {
                self.recentEvents.removeFirst(self.recentEvents.count - 24)
            }
        }
    }

    // MARK: - Power, Thermal, Sleep/Wake & CoreAudio Mic

    private func registerSystemNotifications() {
        let wsNC = NSWorkspace.shared.notificationCenter
        let sleepObs = wsNC.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.broadcastEvents([.systemWillSleep])
            self.isAsleep = true
        }
        let screenSleepObs = wsNC.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.broadcastEvents([.systemWillSleep])
        }
        let powerOffObs = wsNC.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.broadcastEvents([.systemWillPowerOff])
            self.isAsleep = true
        }
        let wakeObs = wsNC.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isAsleep = false
            self.lidSensor.handleWake()
            self.spuIMU.reconnectIfNeeded()
        }
        let thermObs = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let state = ProcessInfo.processInfo.thermalState
            self.stateLock.lock()
            let changed = state != self.lastThermalState
            self.lastThermalState = state
            self.stateLock.unlock()
            if changed {
                self.broadcastEvents([.thermal(state)])
            }
        }

        stateLock.lock()
        workspaceObservers = [sleepObs, screenSleepObs, powerOffObs, wakeObs]
        thermalObserver = thermObs
        stateLock.unlock()
    }

    private func pollSystemTelemetry(emitChanges: Bool) {
        let power = Self.readPowerSources()
        let mic = Self.isMicrophoneActive()
        let thermal = ProcessInfo.processInfo.thermalState

        var emitted: [SensorEvent] = []

        stateLock.lock()
        if power.onAC != lastOnACPower {
            lastOnACPower = power.onAC
            if emitChanges { emitted.append(.charger(power.onAC)) }
        }
        if power.percent != lastBatteryPercent {
            lastBatteryPercent = power.percent
            if emitChanges { emitted.append(.battery(power.percent)) }
        }
        if thermal != lastThermalState {
            lastThermalState = thermal
            if emitChanges { emitted.append(.thermal(thermal)) }
        }
        lastMicActive = mic
        stateLock.unlock()

        if !emitted.isEmpty {
            broadcastEvents(emitted)
        }
    }

    private static func readPowerSources() -> (percent: Int, onAC: Bool) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return (100, true)
        }

        var pct = 100
        var ac = true

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if let state = desc[kIOPSPowerSourceStateKey as String] as? String {
                ac = (state == kIOPSACPowerValue as String)
            }
            if let cur = desc[kIOPSCurrentCapacityKey as String] as? Int {
                pct = max(0, min(100, cur))
            }
            break
        }
        return (pct, ac)
    }

    private static func isMicrophoneActive() -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else {
            return false
        }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var devices = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devices) == noErr else {
            return false
        }

        for dev in devices {
            guard deviceHasInputChannels(dev) else { continue }
            var running: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(dev, &runAddr),
               AudioObjectGetPropertyData(dev, &runAddr, 0, nil, &runSize, &running) == noErr,
               running != 0 {
                return true
            }
        }
        return false
    }

    private static func deviceHasInputChannels(_ device: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectHasProperty(device, &addr),
              AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return false
        }

        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let bufList = raw.assumingMemoryBound(to: AudioBufferList.self)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, bufList) == noErr else {
            return false
        }

        let buffers = UnsafeMutableAudioBufferListPointer(bufList)
        return buffers.contains { $0.mNumberChannels > 0 }
    }
}
