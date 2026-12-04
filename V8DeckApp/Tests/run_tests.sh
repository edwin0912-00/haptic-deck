#!/bin/sh
set -e
cd "$(dirname "$0")/../.."

echo "1) CANON-HD-01 Gate: Single MTActuationActuate ABI declaration..."
ABI_COUNT=$(rg -n -g '*.swift' "typealias MTActuationActuate|typealias ActuatorActuateFn" V8DeckApp/ | wc -l | tr -d ' ')
echo "Found ABI declarations: $ABI_COUNT"
[ "$ABI_COUNT" -eq 1 ] || { echo "FAIL: Expected exactly 1 MTActuationActuate ABI declaration in V8DeckApp/"; exit 1; }
rg -U -n "MTActuationActuateFn = @convention\(c\) \(\s*UnsafeMutableRawPointer,\s*UnsafeMutableRawPointer,\s*UInt32,\s*Float,\s*Float\s*\) -> Int32" V8DeckApp/Core/MTBridge.swift >/dev/null || { echo "FAIL: Canonical Float 5th arg ABI missing"; exit 1; }

echo "2) CANON-HD-01 Gate: Build universal V8Deck.app & verify codesign..."
[ -d V8DeckApp/dist/V8Deck.app ] || { echo "FAIL: V8Deck.app missing"; exit 1; }
codesign --verify --strict V8DeckApp/dist/V8Deck.app
lipo -archs V8DeckApp/dist/V8Deck.app/Contents/MacOS/V8Deck | grep -q "x86_64"
lipo -archs V8DeckApp/dist/V8Deck.app/Contents/MacOS/V8Deck | grep -q "arm64"

echo "3) CANON-HD-01 Gate: Compile & run Core + Sensors + Companion + Lab invariant suite..."
swiftc -O -target arm64-apple-macos13.0 \
  V8DeckApp/Core/SharedContracts.swift \
  V8DeckApp/Core/MTBridge.swift \
  V8DeckApp/Core/MotorArbiter.swift \
  V8DeckApp/Core/ResonanceMap.swift \
  V8DeckApp/Core/LayerMixer.swift \
  V8DeckApp/Core/CPULoadSource.swift \
  V8DeckApp/Core/EngineFSM.swift \
  V8DeckApp/Sensors/TouchSensor.swift \
  V8DeckApp/Sensors/LidAngleSensor.swift \
  V8DeckApp/Sensors/SPUIMU.swift \
  V8DeckApp/Sensors/Recognizers.swift \
  V8DeckApp/Sensors/SensorHub.swift \
  V8DeckApp/Companion/EveVoice.swift \
  V8DeckApp/Companion/WalleVoice.swift \
  V8DeckApp/Companion/DialogueDirector.swift \
  V8DeckApp/Companion/CompanionMode.swift \
  V8DeckApp/Companion/EyesCanvasView.swift \
  V8DeckApp/Lab/BotLabModes.swift \
  V8DeckApp/Living/LivingDeskEngine.swift \
  V8DeckApp/MotorEngine.swift \
  V8DeckApp/Tests/HapticDeckTests.swift \
  -o V8DeckApp/build/HapticDeckTests

./V8DeckApp/build/HapticDeckTests
echo "ALL CANON-HD-01 GATES PASSED"
