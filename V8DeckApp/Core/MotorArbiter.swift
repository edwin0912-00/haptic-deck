import Foundation

// MARK: - Single-Owner Motor Arbiter (CANON-HD-01)

protocol MotorHardwareSink: AnyObject {
    func play(_ tones: [(hz: Double, amp: Double)], ms: Double, level: Float)
    func lastActuationTimeNs() -> UInt64
}

extension MTBridge: MotorHardwareSink {}

final class MotorLease: MotorLeaseHandling {
    let id = UUID()
    let client: MotorClient

    private let sink: MotorHardwareSink
    private var lock = os_unfair_lock()
    private let exitCondition = NSCondition()
    private var revoked: Bool = false
    private var workerAttached: Bool = false
    private var workerExited: Bool = false
    private weak var workerThread: Thread?

    init(client: MotorClient, sink: MotorHardwareSink) {
        self.client = client
        self.sink = sink
    }

    var isRevoked: Bool {
        os_unfair_lock_lock(&lock)
        let r = revoked
        os_unfair_lock_unlock(&lock)
        return r
    }

    /// Associates a worker thread with this lease so `MotorArbiter.acquire` can cancel and join it.
    func bindWorkerThread(_ thread: Thread) {
        exitCondition.lock()
        workerThread = thread
        workerAttached = true
        exitCondition.unlock()
    }

    /// Marks the start of a worker loop execution; pair with `defer { endWorker() }`.
    func beginWorker() {
        exitCondition.lock()
        workerAttached = true
        workerExited = false
        exitCondition.unlock()
    }

    /// Marks the worker loop as exited so a subsequent `acquire` can proceed immediately.
    func endWorker() {
        exitCondition.lock()
        workerExited = true
        exitCondition.broadcast()
        exitCondition.unlock()
    }

    func play(_ tones: [(hz: Double, amp: Double)], ms: Double, level: Float) {
        guard !isRevoked else { return }
        sink.play(tones, ms: ms, level: level)
    }

    func lastActuationTimeNs() -> UInt64 {
        sink.lastActuationTimeNs()
    }

    fileprivate func revokeAndJoin(timeoutMs: Int = 150) {
        os_unfair_lock_lock(&lock)
        revoked = true
        os_unfair_lock_unlock(&lock)

        exitCondition.lock()
        let thread = workerThread
        let shouldWait = workerAttached && !workerExited
        exitCondition.unlock()

        thread?.cancel()

        guard shouldWait else { return }

        let deadline = Date(timeIntervalSinceNow: Double(max(0, timeoutMs)) / 1000.0)
        exitCondition.lock()
        while !workerExited {
            if let t = workerThread, !t.isExecuting && t.isFinished {
                workerExited = true
                break
            }
            if !exitCondition.wait(until: deadline) {
                break
            }
        }
        exitCondition.unlock()
    }
}

final class MotorArbiter {
    static let shared = MotorArbiter()

    private let sink: MotorHardwareSink
    private let acquireQueue = DispatchQueue(label: "com.local.v8deck.motor-arbiter.acquire")
    private var stateLock = os_unfair_lock()
    private var currentLease: MotorLease?

    init(sink: MotorHardwareSink = MTBridge.shared) {
        self.sink = sink
    }

    var activeClient: MotorClient? {
        os_unfair_lock_lock(&stateLock)
        let c = currentLease?.isRevoked == false ? currentLease?.client : nil
        os_unfair_lock_unlock(&stateLock)
        return c
    }

    /// Revokes any prior lease and waits up to `joinTimeoutMs` (default 150ms) for its worker to exit
    /// before issuing and returning the new single-owner lease.
    func acquire(_ client: MotorClient, joinTimeoutMs: Int = 150) -> MotorLease {
        acquireQueue.sync {
            os_unfair_lock_lock(&stateLock)
            let previous = currentLease
            os_unfair_lock_unlock(&stateLock)

            previous?.revokeAndJoin(timeoutMs: joinTimeoutMs)

            let next = MotorLease(client: client, sink: sink)
            os_unfair_lock_lock(&stateLock)
            currentLease = next
            os_unfair_lock_unlock(&stateLock)
            return next
        }
    }

    /// Revokes the active lease if it matches `lease` (or unconditionally if `lease == nil`).
    func release(_ lease: MotorLease? = nil, joinTimeoutMs: Int = 150) {
        acquireQueue.sync {
            os_unfair_lock_lock(&stateLock)
            let active = currentLease
            if let lease, active?.id != lease.id {
                os_unfair_lock_unlock(&stateLock)
                lease.revokeAndJoin(timeoutMs: joinTimeoutMs)
                return
            }
            currentLease = nil
            os_unfair_lock_unlock(&stateLock)

            active?.revokeAndJoin(timeoutMs: joinTimeoutMs)
        }
    }
}
