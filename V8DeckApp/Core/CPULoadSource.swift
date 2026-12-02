import CoreAudio
import Darwin
import Foundation
import IOKit

// MARK: - Mach CPU Load & Environment Monitor (CANON-HD-01)

struct CPULoadSnapshot: Equatable {
    var instantLoad: Double = 0.0
    var smoothedLoad: Double = 0.0
    var micActive: Bool = false
    var clamshellClosed: Bool = false
    var thermalState: ProcessInfo.ThermalState = .nominal
    var timestamp: TimeInterval = 0.0

    var isMutedByEnvironment: Bool {
        micActive || clamshellClosed
    }
}

final class CPULoadSource {
    static let defaultSampleInterval: TimeInterval = 0.5
    static let tauUp: Double = 0.8
    static let tauDown: Double = 3.0

    private var lock = os_unfair_lock()
    private var prevTicks: [UInt32] = []
    private var currentSmoothed: Double = 0.0
    private var externalLidDeg: Double?
    private var latestSnapshot = CPULoadSnapshot()

    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "com.local.v8deck.cpuload", qos: .utility)

    var onSample: ((CPULoadSnapshot) -> Void)?

    deinit {
        stop()
    }

    func start(interval: TimeInterval = CPULoadSource.defaultSampleInterval) {
        stop()
        let dt = max(0.05, interval)
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: dt)
        source.setEventHandler { [weak self] in
            self?.tick(dt: dt)
        }
        os_unfair_lock_lock(&lock)
        timer = source
        os_unfair_lock_unlock(&lock)
        source.resume()
    }

    func stop() {
        os_unfair_lock_lock(&lock)
        let t = timer
        timer = nil
        os_unfair_lock_unlock(&lock)
        t?.cancel()
    }

    func snapshot() -> CPULoadSnapshot {
        os_unfair_lock_lock(&lock)
        let copy = latestSnapshot
        os_unfair_lock_unlock(&lock)
        return copy
    }

    func updateLidAngle(_ lidDeg: Double?) {
        os_unfair_lock_lock(&lock)
        externalLidDeg = lidDeg
        os_unfair_lock_unlock(&lock)
    }

    @discardableResult
    func tick(dt: TimeInterval = CPULoadSource.defaultSampleInterval) -> CPULoadSnapshot {
        let instant = sampleInstantCPULoad()
        let mic = Self.isDefaultInputMicActive()
        let thermal = ProcessInfo.processInfo.thermalState

        os_unfair_lock_lock(&lock)
        let lidDeg = externalLidDeg
        let prevEMA = currentSmoothed
        let nextEMA = Self.updateEMA(current: prevEMA, sample: instant, dt: dt)
        currentSmoothed = nextEMA
        os_unfair_lock_unlock(&lock)

        let clamshell: Bool
        if let lidDeg {
            clamshell = lidDeg < 5.0
        } else {
            clamshell = Self.isIOKitClamshellClosed()
        }

        let snap = CPULoadSnapshot(
            instantLoad: instant,
            smoothedLoad: nextEMA,
            micActive: mic,
            clamshellClosed: clamshell,
            thermalState: thermal,
            timestamp: ProcessInfo.processInfo.systemUptime
        )

        os_unfair_lock_lock(&lock)
        latestSnapshot = snap
        let handler = onSample
        os_unfair_lock_unlock(&lock)

        handler?(snap)
        return snap
    }

    /// Asymmetric EMA with `tau_up = 0.8s` and `tau_down = 3.0s`.
    static func updateEMA(current: Double, sample: Double, dt: Double) -> Double {
        let clampedSample = min(1.0, max(0.0, sample))
        guard dt > 0 else { return current }
        let tau = clampedSample > current ? tauUp : tauDown
        let alpha = 1.0 - exp(-dt / tau)
        return min(1.0, max(0.0, current + alpha * (clampedSample - current)))
    }

    /// Computes instantaneous CPU load in `0...1` using `host_processor_info(PROCESSOR_CPU_LOAD_INFO)`
    /// with 32-bit wrap-around safe subtraction and `vm_deallocate` cleanup.
    func sampleInstantCPULoad() -> Double {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )
        guard kr == KERN_SUCCESS, let cpuInfo else {
            return 0.0
        }
        defer {
            let byteSize = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: cpuInfo), byteSize)
        }

        let stride = Int(CPU_STATE_MAX)
        let count = Int(numCPUs) * stride
        guard count > 0, Int(numCPUInfo) >= count else { return 0.0 }

        var current = [UInt32](repeating: 0, count: count)
        for i in 0..<count {
            current[i] = UInt32(bitPattern: cpuInfo[i])
        }

        os_unfair_lock_lock(&lock)
        let previous = prevTicks
        prevTicks = current
        os_unfair_lock_unlock(&lock)

        guard previous.count == current.count else {
            return 0.0
        }

        var activeTicks: UInt64 = 0
        var totalTicks: UInt64 = 0
        for cpu in 0..<Int(numCPUs) {
            let base = cpu * stride
            let dUser = UInt64(current[base + Int(CPU_STATE_USER)] &- previous[base + Int(CPU_STATE_USER)])
            let dSys = UInt64(current[base + Int(CPU_STATE_SYSTEM)] &- previous[base + Int(CPU_STATE_SYSTEM)])
            let dIdle = UInt64(current[base + Int(CPU_STATE_IDLE)] &- previous[base + Int(CPU_STATE_IDLE)])
            let dNice = UInt64(current[base + Int(CPU_STATE_NICE)] &- previous[base + Int(CPU_STATE_NICE)])

            let active = dUser &+ dSys &+ dNice
            activeTicks &+= active
            totalTicks &+= active &+ dIdle
        }

        guard totalTicks > 0 else { return 0.0 }
        return min(1.0, max(0.0, Double(activeTicks) / Double(totalTicks)))
    }

    /// Checks whether the default CoreAudio input device is currently running somewhere.
    static func isDefaultInputMicActive() -> Bool {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let sysObj = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyData(sysObj, &addr, 0, nil, &size, &device) == noErr,
              device != AudioDeviceID(kAudioObjectUnknown) else {
            return false
        }

        var running: UInt32 = 0
        var runSize = UInt32(MemoryLayout<UInt32>.size)
        var runAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(device, &runAddr),
              AudioObjectGetPropertyData(device, &runAddr, 0, nil, &runSize, &running) == noErr else {
            return false
        }
        return running != 0
    }

    private static func isIOKitClamshellClosed() -> Bool {
        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rootDomain != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(rootDomain) }
        guard let prop = IORegistryEntryCreateCFProperty(
            rootDomain,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return false
        }
        return (prop as? Bool) ?? false
    }
}
