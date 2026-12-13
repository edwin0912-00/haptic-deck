# HapticDeck

Rest a finger on a MacBook trackpad and start a virtual V8. The pulses you feel come from the Force Touch actuator. The same motor can tap out a rhythm or respond to the angle of the lid.

[Run the cockpit](#run-the-cockpit) · [Motor control](#one-motor) · [Build the Mac app](#build-the-mac-app)

![V8 firing sequence and live waveform in the web cockpit](docs/engine-pulses.gif)

## Three ways to feel the engine

- **Compare rhythms.** Start the Muscle V8, let it idle, then change the engine profile. Listen for the spacing of the pulses.
- **Use touch as a throttle.** Hold the pedal and increase pressure. Watch RPM, the frequency readout and the waveform change together.
- **Compare outputs.** Switch between the pad and browser audio to hear what the actuator contributes.

[Full cockpit and engine selector](docs/cockpit.png) · Captured in the web client with simulated engine ticks. The animation is silent.

## Run the cockpit

Use a Force Touch MacBook with macOS, Node.js and the Swift compiler. The first launch builds the [command-line driver](nospeaker/nospeaker.swift).

```sh
git clone https://github.com/edwin0912-00/haptic-deck.git
cd haptic-deck
./start.sh
```

Open [the cockpit](http://127.0.0.1:38910), select **ENGINE** and choose **PAD** for the trackpad alone. **SPK** uses browser audio. Stop the server with Ctrl-C.

For a sensor reading without starting the web interface, run `./nospeaker/build.sh` followed by `./nospeaker/nospeaker --sensors --json`.

## One motor

The native Mac app has several ways to drive a single actuator. Here is what happens between a gesture and a pulse.

| Question | Where to look |
| --- | --- |
| What did the user touch? | [SensorHub](V8DeckApp/Sensors/SensorHub.swift) collects sensor input. Hardware support varies by Mac. |
| How does a start become an idle? | [EngineFSM](V8DeckApp/Core/EngineFSM.swift) models cranking, ignition and running. |
| What happens to a pitch the pad barely reproduces? | [ResonanceMap](V8DeckApp/Core/ResonanceMap.swift) folds pitches toward 660–1050 Hz and handles weak bands such as 1047–1109 Hz. |
| What if another mode takes over? | [MotorArbiter](V8DeckApp/Core/MotorArbiter.swift) revokes the previous worker’s lease before handing over the motor. |

[MTBridge](V8DeckApp/Core/MTBridge.swift) calls a private macOS interface. An OS update can change that interface. The [Web Audio stage](companion-web/index.html) works independently of the motor.

## Build the Mac app

```sh
./V8DeckApp/build_app.sh
./V8DeckApp/Tests/run_tests.sh
open V8DeckApp/dist/V8Deck.app
```

The checks require ripgrep and an Apple silicon Mac. They verify the actuator call signature, code signing, both CPU architectures and the native test suite. A physical listening test still requires a compatible trackpad.

## Credits & License

- MIT License — see [`LICENSE`](LICENSE).
- Core Force Touch haptic tone synthesis originated from [`os6/nospeaker`](https://github.com/os6/nospeaker) by Cody Collier (MIT).

The [original MIT notice](nospeaker/LICENSE) travels with the driver. Thanks to the [Radix UI team](https://www.radix-ui.com/) for the checkbox and slot primitives and [Colin McDonnell and contributors](https://zod.dev/) for Zod. These MIT packages are used by the [optional bb plugin](bb-plugin-v8-deck/package.json). The plugin’s host SDK and registry templates have separate terms that have not been verified here. Apple provides the system frameworks. The private actuator interface may change between OS versions.

**Project maintainer** · [Edwin Novak](https://github.com/edwin0912-00) · [MIT](LICENSE). Existing contributor and third-party notices remain in effect.
