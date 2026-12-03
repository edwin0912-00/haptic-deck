# HapticDeck — MacBook Force Touch Motor as a Living Engine, Robot Companion & Sensor Lab

> Zero speakers required. Drives the MacBook Force Touch Taptic actuator (`MTActuationActuate`) directly into multi-cylinder acoustic engine synthesis, Pixar-inspired expressive voice synthesis, 6 tactile mini-games, and everyday lid / Force Touch / non-`sudo` SPU gyroscope reactions.

Built on top of [`os6/nospeaker`](https://github.com/os6/nospeaker) (MIT License) with a native SwiftUI app, universal macOS CLI, zero-dependency Web Cockpit (`:38910`), Web Companion (`:38920`), standalone WebAudio stage (`:8824`), and BB plugin (`bb-plugin-v8-deck`).

---

## Highlights

- **19 Multi-Cylinder Acoustic Engines + 6-Speed Gearbox (`EngineFSM`)**
  - Odd-fire & cross-plane firing intervals across Inline-4/5/6, V4/V6/V8/V10/V12, Flat-Plane V8, Boxer H4, VR5, W8, W16, and Mazda 13B Rotary.
  - Realistic cranking (`CRANKING -> IGNITION -> CATCH -> WARM_UP -> IDLE -> RUNNING -> REV_LIMIT -> STOPPING` coast-down compression shudders & exhaust cooling ticks).
  - Sweet-spot harmonic folding (`660–1050 Hz`) avoiding MacBook trackpad resonance dead spots (`1047 / 1109 / 1661 / 2093 Hz`).
- **Live MacBook Hardware Sensors — Without `sudo`**
  - **Lid Angle (`0x05AC:0x8104`)**: Auto wake/crank on lid open, spring/fixed throttle modulation, starter cord yank, and graceful shutdown/sleep fade when closing the lid.
  - **Apple Silicon SPU Accelerometer & Gyroscope (`AppleSPUHIDDriver`)**: Woken directly in userland without `sudo`. Tilting the laptop leans left/right V-engine cylinder banks and adds cornering G-load; knocking on the chassis triggers starter/strike/chirp reactions (with anti-self-excitation lockout).
  - **Multitouch & Force Touch Pressure**: `MTRegisterContactFrameCallback` + `NSEvent.pressure` combine across every mode — light touch purrs, medium press spools boost, deep Force Click fires plasma cannon / flat-shift blip / compactor crunch.
  - **Everyday System & Power Hooks**: Live `pmset` AC/battery events (charger plug-in chime, low-battery alert), `NSWorkspace.willSleepNotification` / `screensDidSleepNotification` / `willPowerOffNotification`, CPU build-load autopilot (`Auto CPU` with `OffManual` vs `ParkedAuto`), and active mic/clamshell auto-quiet.
- **Interactive Modes**
  - **Gyro Pad (`--gyro-pad`)**: Twitter pull-to-refresh tactile physics driven by tilt acceleration and departure from a calibrated `(roll₀, pitch₀)` spatial anchor — with `Twitter Pull`, `Detent Wheel`, `Geiger`, and `Wall Boundary` styles plus live range, notch step, deadzone, sensitivity, intensity, and hysteresis tuning.
  - **WALL·E & EVE Companion (`--companion`)**: Animated 60fps eyes + G-major pentatonic / F#->G-transposed synth voices reacting to touch, pressure, lid peek, tilt, and idle banter.
  - **BotLab (`--lab`)**: 6 physical sensor games — **Fidget Safe**, **Starship Airlock**, **Acoustic Bubble Level**, **Plant Radar**, **Lid Accordion**, and **Haptic Typewriter**.

---

## Architecture

```mermaid
flowchart LR
  Sensors["SensorHub (No-Sudo)\nLid Angle · Multitouch · SPU IMU · Power/CPU"] --> Arbiter
  UI["SwiftUI App / Web Deck (:38910)\nWeb Companion (:38920) · CLI"] --> Arbiter
  Arbiter["MotorArbiter (Single Owner Lease)"] --> Mixer["LayerMixer (Normalized Budget ≤ 1.0)"]
  Mixer --> MT["MTBridge (MTActuationActuate Float ABI)"]
  MT --> Actuator["MacBook Force Touch Trackpad Motor"]
```

Canonical architecture invariants live in [`docs/CANON_INDEX.md`](docs/CANON_INDEX.md) and [`docs/CANON_HAPTIC_DECK.md`](docs/CANON_HAPTIC_DECK.md).

---

## Repository Layout

| Directory | Description |
|---|---|
| [`V8DeckApp/`](V8DeckApp/) | Native universal macOS SwiftUI app + Menu Bar Extra (`V8Deck.app`) & `CANON-HD-01` test suite |
| [`nospeaker/`](nospeaker/) | Universal Swift CLI (`--engine-live`, `--sensors-stream`, `--companion`, `--lab`, `signal`) |
| [`web-deck/`](web-deck/) | Zero-dependency Node cockpit (`:38910`) with 25 Hz live sensors, Everyday Scenarios, Eyes, BotLab & Mixer |
| [`web-companion/`](web-companion/) | Fullscreen companion app (`:38920`) with shared top dock (`dock.js`), Safari Force Touch, and `/deck/` proxy |
| [`companion-web/`](companion-web/) | Single-file WebAudio stage (`index.html`) featuring synth characters *Roli* & *Nova* |
| [`bb-plugin-v8-deck/`](bb-plugin-v8-deck/) | TypeScript/React BB plugin wrapping the haptic engine & visualizer |
| [`docs/`](docs/) | Architectural canons (`CANON_INDEX.md`, `CANON_HAPTIC_DECK.md`) |

---

## Quick Start (macOS 13+, Apple Silicon / Intel)

### 1. One-Command Launch (`http://127.0.0.1:38910`)
```bash
./start.sh
```
Includes:
- **Minimalist Cockpit**: Matte obsidian UI with Engine (`ENGINE`), Robot Eyes (`WALL·E & EVE`), Physical Lab (`LAB`), and Live Hardware Scenarios (`SENSORS`) + collapsible Mixer/Preset drawer
- **25 Hz Live Hardware Telemetry**: Lid Angle (`Auto / Spring / Fixed / Cord`), Trackpad finger mirror, non-`sudo` SPU Gyro/Accel, and `pmset` battery/AC status
- **Dual Output (`PAD` / `SPK` / `+2`)**: Drive the real MacBook Force Touch motor, synthesize clean WebAudio in browser/iPhone speakers, or both
- **Standby Silence Guarantee**: Passive background tracking stays 100% silent in `STANDBY` unless explicitly enabled (`Standby Haptics`) or an active mode is running

### 2. CLI Direct Usage
```bash
./nospeaker/build.sh
./nospeaker/nospeaker --sensors --json
./nospeaker/nospeaker --engine-live --engine muscle-v8
```

### 3. Build & Run the Native SwiftUI App + Canon Gates
```bash
./V8DeckApp/build_app.sh
./V8DeckApp/Tests/run_tests.sh
open V8DeckApp/dist/V8Deck.app
```

### 4. Optional Companion Web Stage (`:38920`)
```bash
node web-companion/server.mjs
```

---

## Everyday Scenarios Matrix

| Everyday Action | Sensor / Hook | Haptic + Visual Result |
|---|---|---|
| Open lid / brisk lift | `LidAngleSensor` (`θ̇` & `θ`) | Starter crank -> catch -> idle or robot wake |
| Close lid / sleep / power off | `Lid < 22°` / `NSWorkspace` power/sleep | Compression shudder coast-down & sleepy sigh |
| Tilt MacBook left / right | Non-`sudo` `AppleSPUHIDDriver` roll/pitch | Cylinder bank L/R shift, corner G-load boost, horizon tilt |
| Light touch vs Force Click | `MTRegisterContactFrameCallback` + `NSEvent` | Purr / idle murmur -> boost spool -> plasma / flat-shift |
| Plug / unplug charger | `pmset` / `IOPSCopyPowerSourcesInfo` | MagSafe welcome chime or low-battery warning |
| Heavy compile / build | `host_processor_info` CPU load FSM | Auto-revving engine across gears + `Build OK` bell |

---

## Credits & License

- MIT License — see [`LICENSE`](LICENSE).
- Core Force Touch haptic tone synthesis originated from [`os6/nospeaker`](https://github.com/os6/nospeaker) by Cody Collier (MIT).
