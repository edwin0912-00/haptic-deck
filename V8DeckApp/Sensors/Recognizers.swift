import Foundation
import simd

// MARK: - Deterministic State-Machine Recognizers over SensorFrame Windows

/// Pure deterministic gesture/event recognizers operating on `SensorFrame` timestamps.
/// Easily unit-testable over recorded `[SensorFrame]` arrays without live hardware.
final class SensorRecognizers {
    // Touch tracking
    private var wasTouching = false
    private var wasMultiTouch = false
    private var downTime: Double = 0.0
    private var downX: Float = 0.5
    private var maxDownPressure: Double = 0.0
    private var totalTravel: Double = 0.0
    private var lastTouchPos = SIMD2<Double>.zero
    private var lastFrameTimestamp: Double = 0.0
    private var lastTapTime: Double?
    private var lastTapX: Float = 0.5

    // Stillness / rest (>1.2s)
    private var stillAnchor = SIMD2<Double>.zero
    private var stillSince: Double = 0.0
    private var didEmitRest = false

    // Force press (>0.65 for >250ms)
    private var forceStartTime: Double?
    private var didEmitForcePress = false

    // Stroke & tickle (>=3 direction reversals / 1s)
    private var lastStrokeEmitTime: Double = -10.0
    private var legDelta = SIMD2<Double>.zero
    private var prevLegDir: SIMD2<Double>?
    private var reversalTimes: [Double] = []
    private var lastTickleEmitTime: Double = -10.0

    // Hand hold (2 fingers <0.12 distance for 0.6s)
    private var handHoldStartTime: Double?
    private var didEmitHandHold = false

    // Touch edges (±50 ms knock suppression)
    private var touchEdgeTimestamps: [Double] = []

    // Knock clustering & frame-based fallback
    private var prevGravity: SIMD3<Double>?
    private var lastRawKnockTime: Double = -10.0
    private var pendingKnockSide: KnockSide?
    private var pendingKnockCount: Int = 0
    private var pendingKnockTimes: [Double] = []
    private var lastPendingKnockTime: Double = -10.0

    // Shake & tilt (6°/3° hysteresis)
    private var lastShakeEmitTime: Double = -10.0
    private var isTilted = false
    private var lastEmittedRoll: Double = 0.0
    private var lastEmittedPitch: Double = 0.0

    // Lid gestures
    private var prevLidDeg: Double?
    private var wasLidClosed = false
    private var minRecentLidDeg: Double = 90.0
    private var maxRecentLidDeg: Double = 90.0
    private var peekSettledSince: Double?
    private var didEmitPeekThisLift = false
    private var lastLidOpenedTime: Double = -10.0
    private var lastLidClosingTime: Double = -10.0
    private var lastLidSnapTime: Double = -10.0
    private var lidNodExtreme: Double?
    private var lidNodDir: Int = 0
    private var lidNodReversals: [Double] = []
    private var lastLidNodTime: Double = -10.0

    func reset() {
        wasTouching = false
        wasMultiTouch = false
        downTime = 0.0
        downX = 0.5
        maxDownPressure = 0.0
        totalTravel = 0.0
        lastTouchPos = .zero
        lastFrameTimestamp = 0.0
        lastTapTime = nil
        stillSince = 0.0
        didEmitRest = false
        forceStartTime = nil
        didEmitForcePress = false
        lastStrokeEmitTime = -10.0
        legDelta = .zero
        prevLegDir = nil
        reversalTimes.removeAll()
        lastTickleEmitTime = -10.0
        handHoldStartTime = nil
        didEmitHandHold = false
        touchEdgeTimestamps.removeAll()

        prevGravity = nil
        lastRawKnockTime = -10.0
        pendingKnockSide = nil
        pendingKnockCount = 0
        pendingKnockTimes.removeAll()
        lastPendingKnockTime = -10.0

        lastShakeEmitTime = -10.0
        isTilted = false
        lastEmittedRoll = 0.0
        lastEmittedPitch = 0.0

        prevLidDeg = nil
        wasLidClosed = false
        minRecentLidDeg = 90.0
        maxRecentLidDeg = 90.0
        peekSettledSince = nil
        didEmitPeekThisLift = false
        lastLidOpenedTime = -10.0
        lastLidClosingTime = -10.0
        lastLidSnapTime = -10.0
        lidNodExtreme = nil
        lidNodDir = 0
        lidNodReversals.removeAll()
        lastLidNodTime = -10.0
    }

    /// Processes a single `SensorFrame` and returns all `SensorEvent`s recognized on this tick.
    func process(frame: SensorFrame) -> [SensorEvent] {
        var events: [SensorEvent] = []
        let t = frame.timestamp

        processTouch(frame: frame, t: t, into: &events)
        processIMUAndKnocks(frame: frame, t: t, into: &events)
        processLid(frame: frame, t: t, into: &events)

        lastFrameTimestamp = t
        return events
    }

    /// Processes an entire recorded array of `SensorFrame`s deterministically.
    func processAll(_ frames: [SensorFrame], flushTailSeconds: Double = 0.40) -> [SensorEvent] {
        var out: [SensorEvent] = []
        for f in frames {
            out.append(contentsOf: process(frame: f))
        }
        if let lastT = frames.last?.timestamp {
            out.append(contentsOf: flushPending(at: lastT + flushTailSeconds))
        }
        return out
    }

    /// Records a pre-classified knock pulse (e.g. from `SPUIMU`'s 20 Hz HPF) into the multi-knock clusterer.
    func recordKnockPulse(side: KnockSide, at timestamp: Double, lidVel: Double = 0.0) {
        guard abs(lidVel) <= 5.0 else { return }
        guard !hasTouchEdgeNear(timestamp) else { return }
        enqueueKnockPulse(side: side, at: timestamp)
    }

    /// Flushes any debounced multi-knock cluster whose grouping window has elapsed by `timestamp`.
    func flushPending(at timestamp: Double) -> [SensorEvent] {
        guard let side = pendingKnockSide, pendingKnockCount > 0 else { return [] }
        guard (timestamp - lastPendingKnockTime) >= 0.30 else { return [] }

        // Anti-self-excitation: suppress if a touch down/up edge arrived within ±50 ms of any knock pulse
        let edgeConflict = pendingKnockTimes.contains { hasTouchEdgeNear($0) }
        let count = pendingKnockCount
        let times = pendingKnockTimes
        let delays = zip(times, times.dropFirst()).map { max(0.05, $1 - $0) }
        pendingKnockSide = nil
        pendingKnockCount = 0
        pendingKnockTimes.removeAll()

        if edgeConflict {
            return []
        }
        return [
            .knock(side: side, count: count),
            .knockPattern(delays: delays, side: side)
        ]
    }

    // MARK: - Touch Recognizers

    private func processTouch(frame: SensorFrame, t: Double, into events: inout [SensorEvent]) {
        let active = frame.touches.filter { $0.down }
        let touchCount = active.count

        if (wasTouching && touchCount == 0) || (!wasTouching && touchCount > 0) {
            touchEdgeTimestamps.append(t)
            touchEdgeTimestamps.removeAll { (t - $0) > 1.0 }
        }

        // Hand hold: 2 fingers < 0.12 distance for 0.6s
        if touchCount >= 2 {
            wasMultiTouch = true
            let p0 = SIMD2<Double>(Double(active[0].x), Double(active[0].y))
            let p1 = SIMD2<Double>(Double(active[1].x), Double(active[1].y))
            let dist = simd_length(p0 - p1)
            if dist < 0.12 {
                if handHoldStartTime == nil {
                    handHoldStartTime = t
                } else if !didEmitHandHold, let start = handHoldStartTime, (t - start) >= 0.6 {
                    let avgP = max(frame.maxPressure, Double(active[0].pressure + active[1].pressure) * 0.5)
                    events.append(.handHold(pressure: avgP))
                    didEmitHandHold = true
                }
            } else {
                handHoldStartTime = nil
                didEmitHandHold = false
            }
        } else {
            handHoldStartTime = nil
            didEmitHandHold = false
        }

        if touchCount == 1 {
            let c = active[0]
            let pos = SIMD2<Double>(Double(c.x), Double(c.y))
            let pressure = max(frame.maxPressure, Double(c.pressure))

            if !wasTouching {
                wasTouching = true
                wasMultiTouch = false
                downTime = t
                downX = c.x
                maxDownPressure = pressure
                totalTravel = 0.0
                lastTouchPos = pos
                stillAnchor = pos
                stillSince = t
                didEmitRest = false
                forceStartTime = pressure > 0.65 ? t : nil
                didEmitForcePress = false
                legDelta = .zero
                prevLegDir = nil
                reversalTimes.removeAll()
            } else {
                maxDownPressure = max(maxDownPressure, pressure)
                let delta = pos - lastTouchPos
                let stepDist = simd_length(delta)
                totalTravel += stepDist
                let dt = max(1e-4, t - lastFrameTimestamp)
                let speed = stepDist / dt
                lastTouchPos = pos

                // Rest (>1.2s stationary)
                if simd_length(pos - stillAnchor) < 0.025 {
                    if !didEmitRest, (t - stillSince) > 1.2 {
                        events.append(.rest(x: c.x, pressure: pressure))
                        didEmitRest = true
                    }
                } else {
                    stillAnchor = pos
                    stillSince = t
                    didEmitRest = false
                }

                // Force Press (pressure > 0.65 for > 250ms)
                if pressure > 0.65 {
                    if forceStartTime == nil {
                        forceStartTime = t
                    } else if !didEmitForcePress, let fStart = forceStartTime, (t - fStart) > 0.25 {
                        events.append(.forcePress(x: c.x, pressure: pressure))
                        didEmitForcePress = true
                    }
                } else {
                    forceStartTime = nil
                    didEmitForcePress = false
                }

                // Tickle (>=3 direction reversals / 1s)
                legDelta += delta
                let legLen = simd_length(legDelta)
                if legLen >= 0.02 {
                    let dir = legDelta / legLen
                    if let prev = prevLegDir, simd_dot(dir, prev) < -0.45 {
                        reversalTimes.append(t)
                    }
                    prevLegDir = dir
                    legDelta = .zero
                }
                reversalTimes.removeAll { (t - $0) > 1.0 }
                if reversalTimes.count >= 3, (t - lastTickleEmitTime) >= 0.45 {
                    events.append(.tickle(x: c.x))
                    lastTickleEmitTime = t
                    reversalTimes.removeAll()
                }

                // Stroke
                if speed > 0.08, totalTravel > 0.035, (t - lastStrokeEmitTime) >= 0.06 {
                    events.append(.stroke(x: c.x, speed: speed, pressure: pressure))
                    lastStrokeEmitTime = t
                }
            }
        } else if touchCount == 0, wasTouching {
            let duration = t - downTime
            if !wasMultiTouch, duration < 0.30, totalTravel < 0.04, !didEmitForcePress {
                if let prevT = lastTapTime, (t - prevT) < 0.350, abs(downX - lastTapX) < 0.15 {
                    events.append(.doubleTap(x: downX))
                    lastTapTime = nil
                } else {
                    events.append(.tap(x: downX, pressure: maxDownPressure))
                    lastTapTime = t
                    lastTapX = downX
                }
            }
            wasTouching = false
            wasMultiTouch = false
            forceStartTime = nil
            didEmitForcePress = false
            didEmitRest = false
            reversalTimes.removeAll()
        } else if touchCount > 1 {
            wasTouching = true
        }
    }

    // MARK: - IMU, Knock, Shake & Tilt Recognizers

    private func processIMUAndKnocks(frame: SensorFrame, t: Double, into events: inout [SensorEvent]) {
        // Shake from |gyro|
        if let gyro = frame.gyro {
            let mag = simd_length(gyro)
            if mag > 160.0, (t - lastShakeEmitTime) >= 0.80 {
                events.append(.shake)
                lastShakeEmitTime = t
            }
        }

        // Tilt with 6°/3° hysteresis
        let absRoll = abs(frame.rollDeg)
        let absPitch = abs(frame.pitchDeg)
        if !isTilted {
            if absRoll >= 6.0 || absPitch >= 6.0 {
                isTilted = true
                lastEmittedRoll = frame.rollDeg
                lastEmittedPitch = frame.pitchDeg
                events.append(.tilt(roll: frame.rollDeg, pitch: frame.pitchDeg))
            }
        } else {
            if absRoll < 3.0 && absPitch < 3.0 {
                isTilted = false
            } else if abs(frame.rollDeg - lastEmittedRoll) >= 2.0 || abs(frame.pitchDeg - lastEmittedPitch) >= 2.0 {
                lastEmittedRoll = frame.rollDeg
                lastEmittedPitch = frame.pitchDeg
                events.append(.tilt(roll: frame.rollDeg, pitch: frame.pitchDeg))
            }
        }

        // Frame-based knock detection fallback (useful when testing recorded [SensorFrame] arrays directly)
        if let g = frame.gravity {
            if let prev = prevGravity, abs(frame.lidVel) <= 5.0, !hasTouchEdgeNear(t), (t - lastRawKnockTime) >= 0.09 {
                let dg = g - prev
                let lat = abs(dg.x)
                let fb = abs(dg.y)
                let vert = abs(dg.z)
                if lat >= 0.14 && lat >= vert * 0.45 {
                    enqueueKnockPulse(side: dg.x < 0 ? .left : .right, at: t)
                    lastRawKnockTime = t
                } else if fb >= 0.18 && fb >= vert * 0.55 {
                    enqueueKnockPulse(side: .center, at: t)
                    lastRawKnockTime = t
                }
            }
            prevGravity = g
        }

        events.append(contentsOf: flushPending(at: t))
    }

    private func enqueueKnockPulse(side: KnockSide, at timestamp: Double) {
        if let currentSide = pendingKnockSide, currentSide == side, (timestamp - lastPendingKnockTime) <= 0.40 {
            pendingKnockCount += 1
        } else if pendingKnockSide != nil, (timestamp - lastPendingKnockTime) <= 0.40 {
            pendingKnockCount += 1
        } else {
            pendingKnockSide = side
            pendingKnockCount = 1
            pendingKnockTimes.removeAll()
        }
        pendingKnockTimes.append(timestamp)
        lastPendingKnockTime = timestamp
    }

    private func hasTouchEdgeNear(_ timestamp: Double) -> Bool {
        touchEdgeTimestamps.contains { abs(timestamp - $0) <= 0.050 }
    }

    // MARK: - Lid Recognizers

    private func processLid(frame: SensorFrame, t: Double, into events: inout [SensorEvent]) {
        guard let angle = frame.lidDeg else { return }

        if prevLidDeg == nil {
            prevLidDeg = angle
            wasLidClosed = angle < 8.0
            minRecentLidDeg = angle
            maxRecentLidDeg = angle
            lidNodExtreme = angle
            return
        }

        minRecentLidDeg = min(minRecentLidDeg, angle)
        maxRecentLidDeg = max(maxRecentLidDeg, angle)

        // lidSnap: fast yank |lidVel| > 110°/s
        if abs(frame.lidVel) > 110.0, (t - lastLidSnapTime) >= 0.45 {
            events.append(.lidSnap)
            lastLidSnapTime = t
        }

        // lidNod: 2 reversals of 3–10° within 1.2s
        if let extreme = lidNodExtreme {
            let diff = angle - extreme
            if lidNodDir == 0 {
                if abs(diff) >= 3.0 {
                    lidNodDir = diff > 0 ? 1 : -1
                    lidNodExtreme = angle
                }
            } else if lidNodDir > 0 {
                if angle >= extreme {
                    lidNodExtreme = angle
                } else if (extreme - angle) >= 3.0 {
                    if (extreme - angle) <= 10.0 {
                        lidNodReversals.append(t)
                    } else {
                        lidNodReversals.removeAll()
                    }
                    lidNodDir = -1
                    lidNodExtreme = angle
                }
            } else {
                if angle <= extreme {
                    lidNodExtreme = angle
                } else if (angle - extreme) >= 3.0 {
                    if (angle - extreme) <= 10.0 {
                        lidNodReversals.append(t)
                    } else {
                        lidNodReversals.removeAll()
                    }
                    lidNodDir = 1
                    lidNodExtreme = angle
                }
            }
        }
        lidNodReversals.removeAll { (t - $0) > 1.2 }
        if lidNodReversals.count >= 2, (t - lastLidNodTime) >= 1.0 {
            events.append(.lidNod)
            lastLidNodTime = t
            lidNodReversals.removeAll()
        }

        // lidOpened / lidPeek / lidClosing
        if angle < 8.0 {
            wasLidClosed = true
            didEmitPeekThisLift = false
            peekSettledSince = nil
            maxRecentLidDeg = angle
        } else if wasLidClosed {
            if angle >= 45.0 {
                if (t - lastLidOpenedTime) >= 1.0 {
                    events.append(.lidOpened)
                    lastLidOpenedTime = t
                }
                wasLidClosed = false
                peekSettledSince = nil
            } else if angle >= 10.0 && angle <= 38.0 {
                if abs(frame.lidVel) < 12.0 {
                    if peekSettledSince == nil {
                        peekSettledSince = t
                    } else if !didEmitPeekThisLift, let since = peekSettledSince, (t - since) >= 0.12 {
                        events.append(.lidPeek)
                        didEmitPeekThisLift = true
                    }
                } else if frame.lidVel < -10.0, !didEmitPeekThisLift {
                    events.append(.lidPeek)
                    didEmitPeekThisLift = true
                } else {
                    peekSettledSince = nil
                }
            }
        } else {
            if let prev = prevLidDeg, prev >= 25.0, angle < 25.0, frame.lidVel < -15.0, (t - lastLidClosingTime) >= 1.0 {
                events.append(.lidClosing)
                lastLidClosingTime = t
            }
            if angle >= 45.0 {
                minRecentLidDeg = angle
            }
        }

        prevLidDeg = angle
    }
}
