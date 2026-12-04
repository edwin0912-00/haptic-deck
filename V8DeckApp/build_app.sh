#!/bin/sh
set -e
cd "$(dirname "$0")"

mkdir -p build dist/V8Deck.app/Contents/MacOS dist/V8Deck.app/Contents/Resources

SWIFT_FILES=(
  Core/SharedContracts.swift
  Core/MTBridge.swift
  Core/MotorArbiter.swift
  Core/ResonanceMap.swift
  Core/LayerMixer.swift
  Core/CPULoadSource.swift
  Core/EngineFSM.swift
  Sensors/TouchSensor.swift
  Sensors/LidAngleSensor.swift
  Sensors/SPUIMU.swift
  Sensors/Recognizers.swift
  Sensors/SensorHub.swift
  Companion/EveVoice.swift
  Companion/WalleVoice.swift
  Companion/DialogueDirector.swift
  Companion/CompanionMode.swift
  Companion/EyesCanvasView.swift
  Lab/BotLabModes.swift
  Living/LivingDeskEngine.swift
  MotorEngine.swift
  EngineCanvasView.swift
  MenuBarPopoverView.swift
  V8DeckApp.swift
)

echo "Building arm64..."
swiftc -O -target arm64-apple-macos13.0 "${SWIFT_FILES[@]}" -o build/V8Deck-arm64

echo "Building x86_64..."
swiftc -O -target x86_64-apple-macos13.0 "${SWIFT_FILES[@]}" -o build/V8Deck-x86_64

lipo -create build/V8Deck-arm64 build/V8Deck-x86_64 -output dist/V8Deck.app/Contents/MacOS/V8Deck
strip -x dist/V8Deck.app/Contents/MacOS/V8Deck || true

cat > dist/V8Deck.app/Contents/Info.plist << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>V8Deck</string>
  <key>CFBundleIdentifier</key>
  <string>com.local.v8deck</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>V8 Deck</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>2.0.0</string>
  <key>CFBundleVersion</key>
  <string>2</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

codesign --force --sign - dist/V8Deck.app
codesign --verify --strict dist/V8Deck.app

rm -f dist/V8Deck.zip
ditto -c -k --sequesterRsrc --keepParent dist/V8Deck.app dist/V8Deck.zip

ls -lh dist/V8Deck.zip
du -sh dist/V8Deck.app
lipo -archs dist/V8Deck.app/Contents/MacOS/V8Deck
