# CANON-HD-01: Haptic Deck, Engine Audio, Sensors & Companion Invariants

## 1. Single Canonical `MTActuationActuate` ABI (`MTBridge.swift`)
- `MTActuationActuate` MUST be declared once in `V8DeckApp/Core/MTBridge.swift` with signature:
  `@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32, Float, Float) -> Int32`
- Never declare a competing `Int32` 5th-parameter signature anywhere in `V8DeckApp/` (breaks `arm64` float register `s1`).
- `MTDeviceCreateList()` must be retained safely (`takeRetainedValue()` stored in Swift `CFArray` or released cleanly) with zero leaks.

## 2. Single-Owner Motor Lease (`MotorArbiter.swift`)
- At any instant, at most ONE active `MotorLease` owns the hardware actuator (`Engine`, `Companion`, `Lab`, or `Preset`).
- Acquiring a lease MUST revoke and `join` the prior worker thread before issuing commands to `MTBridge`.

## 3. Haptic Safety & Budget Invariants (`LayerMixer.swift` + `ToneScheduler.swift`)
- Every actuation call obeys `0.0 <= level <= 1.0` and normalized relative tone weights `Σ(amp_i) == 1.0`.
- Disabling/muting a mixer band MUST reduce total output level rather than boosting remaining bands:
  `level = master * envelope * min(sumOfActiveBandWeights, 1.0)`.
- High-RPM engine synthesis (> ~1500 RPM) aggregates crank firings inside `10–25 ms` windows with integer-period packet lengths (`seg = round(k * f) / f`) and keeps primary acoustic energy inside the trackpad sweet spot (`660–1050 Hz`, avoiding `1047–1109 Hz` / `1661 Hz` / `2093 Hz` dead spots) via a 6-speed gearbox.

## 4. Force Touch / Touchpad Pressure Across ALL Modes
- Touchpad contact (`MTRegisterContactFrameCallback` `size`) and AppKit Force Touch (`NSEvent.pressure`) combine into `maxPressure ∈ [0, 1]`.
- Every mode MUST respond visibly and haptically to `maxPressure`:
  - **EngineMode**: turbo boost / exhaust valve cutout + launch/flat-shift intensity.
  - **CompanionMode (EVE / WALL·E)**: light purr/whirr vs deep giggle/trash-compactor crunch.
  - **BotLab**: seal resistance / safe detent weight / accordion bellows boost / radar gain / level sensitivity.

## 5. Sensor Safety, Gyroscope Load & Everyday System Hooks (`SensorHub`)
- `LidAngleSensor` (`0x05AC:0x8104`, UP `0x20`, U `0x8A`) and `TouchSensor` work without `sudo`.
- `SPUIMU` (`AppleSPUHIDDevice`, UP `0xFF00`, U `3/9`) wakes `AppleSPUHIDDriver` properties directly without `sudo` (with optional Unix socket `~/.v8deck/imu.sock` fallback) and MUST suppress knock triggers during motor actuations + `80 ms` tail, lid motion `|θ̇| > 5°/s`, and touch/click edges `±50 ms`.
- Gyroscope `rollDeg` / `pitchDeg` modulate Engine cornering load (`gyroCornerLoad ∈ [0, 1]`) and left/right bank heat bias (`lateralBankBias ∈ [-1, 1]`) while keeping total actuation budget strictly bounded within `[0, 1]`.
- **Gyro Pad Mode (`--gyro-pad` / `/api/gyro-pad`)**: Elastic Twitter pull-to-refresh tactile physics driven by tilt angular velocity/acceleration (`motion`) and/or spatial departure radius (`spatial` relative to anchored `(roll₀, pitch₀)`), supporting configurable trigger styles (`twitter`, `detent`, `geiger`, `boundary`), `rangeDeg`, `deadzoneDeg`, `stepDeg`, `motionSens`, `intensity`, and unlatch `hysteresis`.
- Everyday system & lid lifecycle hooks (`lidOpened`, `lidClosing`, `charger(onAC)`, `battery`, `willSleepNotification`, `screensDidSleepNotification`, `willPowerOffNotification`) trigger wake/crank, solar charge chime, or graceful coast-down / farewell chimes automatically when an active mode or explicit `standbyHaptics` opt-in is enabled.
- **Standby Silence Guarantee**: When `mode == "stopped"` and `standbyHaptics == false` (default), passive background sensor streams (`--sensors-stream`) MUST NOT fire physical actuator ticks/buzzes from casual finger contact (`touch.size`) or minor ambient vibrations.
- Clamshell (`lidDeg < 5°`) and active microphone / DND mute physical output in `Auto CPU` mode without overwriting `OffManual`.

### 5.1 Living Desk Mode (`LivingDeskEngine` & Minimal Top-Right Menu Bar)
- Living Mode uses `MotorClient.living` via `MotorArbiter.shared.acquire(.living)` and yields cleanly whenever `Engine`, `Companion`, or `BotLab` takes exclusive motor ownership (`Engine` running does not double-fire Living clicks/detents).
- **Knock Rhythm Duel (`KnockDuelStateMachine`)**: Recognizes human knock cadence (`.knockPattern(delays, side)`) via `SPUIMU` HPF impulses, mirrors the user's exact count & inter-tap timing (`±0.26 s` match window), and escalates into playful counter-challenges (`2 -> 3 -> 4` beats). MUST enter strict echo lockout (`playbackDuration + >= 160 ms` settling tail, plus `MTBridge.lastActuationTimeNs` hardware 80 ms guard) so trackpad echoes NEVER re-trigger an infinite loop.
- **Everyday Micro-Feel**: 10° hinge watchmaker detents & lid peek/open/close cues (`LidAngleSensor`), trackpad tactile click/Force-Click textures (`.tap` / `.forcePress` / `.leftMouseDown` with `90 ms` dedup), idle-wake greeting, MagSafe AC chime, and optional Menu Bar-only (`NSApplication.ActivationPolicy.accessory`) unobtrusive living background mode. All Living haptics strictly honor the **Standby Silence Guarantee** (muted on Quiet pause, active mic calls, clamshell closed, and system sleep).

## 6. Automated Gate
- Run `V8DeckApp/Tests/run_tests.sh` to verify single-ABI grep gate, mixer budget math, arbiter concurrency lease safety, CPU FSM hysteresis, gyroscope cornering/bias math, Knock Rhythm Duel pattern echo/match/anti-self-echo lockout tests, and sensor recognizer trace tests.
