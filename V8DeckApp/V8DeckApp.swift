import AppKit
import Combine
import SwiftUI

enum DeckTab: String, CaseIterable, Identifiable {
    case engines = "Двигуни & КПП"
    case companion = "WALL·E & EVE"
    case lab = "BotLab (Сенсори)"
    case tuner = "Тюнер / Мікшер"

    var id: String { rawValue }
}

@main
struct V8DeckApp: App {
    @StateObject private var controller = HapticDeckController()
    @StateObject private var sensorHub = SensorHub()
    @StateObject private var companion = CompanionMode()
    @StateObject private var lab = BotLabEngine()
    @StateObject private var living = LivingDeskEngine()
    @State private var selectedTab: DeckTab = .engines
    @State private var wired = false
    @State private var didHideInitialWindow = false
    @State private var frameCancellable: AnyCancellable?
    @AppStorage("v8.menuBarOnly") private var menuBarOnly: Bool = true

    init() {
        let mbOnly = UserDefaults.standard.object(forKey: "v8.menuBarOnly") as? Bool ?? true
        NSApplication.shared.setActivationPolicy(mbOnly ? .accessory : .regular)
        if !mbOnly {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    private var menuBarSymbol: String {
        if controller.running { return "gauge.with.dots.needle.67percent" }
        if living.quietMuted || living.silencedReason != nil { return "waveform.slash" }
        if living.beatDots.contains(true) { return "dot.radiowaves.left.and.right" }
        return "waveform"
    }

    var body: some Scene {
        Window("V8 Trackpad Deck", id: "main") {
            DeckRootView(
                controller: controller,
                sensorHub: sensorHub,
                companion: companion,
                lab: lab,
                living: living,
                selectedTab: $selectedTab
            )
            .frame(minWidth: 780, minHeight: 700)
            .preferredColorScheme(.dark)
            .onAppear {
                setupWiring()
                if menuBarOnly && !didHideInitialWindow {
                    didHideInitialWindow = true
                    DispatchQueue.main.async {
                        NSApp.windows
                            .filter { $0.title == "V8 Trackpad Deck" }
                            .forEach { $0.close() }
                    }
                }
            }
        }
        .defaultSize(width: 920, height: 820)

        MenuBarExtra("V8 Deck", systemImage: menuBarSymbol) {
            MenuBarPopoverView(
                controller: controller,
                sensorHub: sensorHub,
                companion: companion,
                lab: lab,
                living: living,
                menuBarOnly: $menuBarOnly,
                onSwitchTab: { tab in selectedTab = tab },
                onApplyMenuBarPolicy: { applyMenuBarPolicy($0) }
            )
            .onAppear { setupWiring() }
        }
        .menuBarExtraStyle(.window)
    }

    private func applyMenuBarPolicy(_ onlyMenuBar: Bool) {
        menuBarOnly = onlyMenuBar
        NSApplication.shared.setActivationPolicy(onlyMenuBar ? .accessory : .regular)
        if !onlyMenuBar {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    private func setupWiring() {
        guard !wired else { return }
        wired = true
        sensorHub.start()

        living.attach(
            sensorHub: sensorHub,
            leaseProvider: { [weak controller] in
                controller?.acquireExternalLease(for: .living)
            },
            isExternalBusy: { [weak controller] in
                guard let controller else { return true }
                return controller.running || controller.activeMode == .companion || controller.activeMode == .lab
            },
            quietScaleProvider: { [weak controller] in
                controller?.quietProfile.masterScale ?? 1.0
            }
        )

        frameCancellable = sensorHub.$latestFrame
            .receive(on: RunLoop.main)
            .sink { [weak controller, weak companion, weak lab, weak living] frame in
                guard let controller else { return }
                controller.updateSensorFrame(frame)
                living?.ingest(frame: frame)
                if controller.activeMode == .companion {
                    companion?.ingest(frame: frame)
                } else if controller.activeMode == .lab {
                    lab?.ingest(frame: frame)
                }
            }

        _ = sensorHub.addEventHandler { [weak controller, weak companion, weak lab, weak living] event in
            guard let controller else { return }
            switch controller.activeMode {
            case .engine:
                if !controller.running {
                    living?.handle(event: event)
                }
                switch event {
                case .knock(let side, let count):
                    let duelActive = (living?.enabled == true && living?.knockDuelEnabled == true)
                    if !controller.running && duelActive {
                        break
                    }
                    if count >= 2 {
                        if controller.running && controller.fsmState != .stopping {
                            controller.stop()
                        } else {
                            controller.startEngine()
                        }
                    } else if controller.running && side == .right {
                        controller.shiftUp()
                    } else if controller.running && side == .left {
                        controller.shiftDown()
                    }
                case .lidSnap, .lidOpened:
                    if living?.enabled == true && living?.hingeFeelEnabled == true && !controller.running {
                        break
                    }
                    if !controller.running {
                        controller.startEngine()
                    } else {
                        controller.blip()
                    }
                case .lidClosing, .systemWillSleep, .systemWillPowerOff:
                    if controller.running && controller.fsmState != .stopping {
                        controller.stop()
                    }
                case .charger(let onAC):
                    if onAC && controller.running {
                        controller.blip()
                    }
                case .forcePress(_, let pressure):
                    controller.setBoostPressure(pressure)
                default:
                    break
                }
            case .companion:
                companion?.handle(event: event)
            case .lab:
                lab?.handle(event: event)
            case .presets:
                break
            }
        }
    }
}

struct DeckRootView: View {
    @ObservedObject var controller: HapticDeckController
    @ObservedObject var sensorHub: SensorHub
    @ObservedObject var companion: CompanionMode
    @ObservedObject var lab: BotLabEngine
    @ObservedObject var living: LivingDeskEngine
    @Binding var selectedTab: DeckTab

    var body: some View {
        VStack(spacing: 0) {
            // Top mode bar + live sensor/pressure strip
            HStack(spacing: 10) {
                Picker("Режим", selection: $selectedTab) {
                    ForEach(DeckTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: selectedTab) { newTab in
                    switchTab(newTab)
                }

                Spacer(minLength: 8)

                // Live Force Touch / Sensor indicator
                HStack(spacing: 6) {
                    Image(systemName: "hand.tap.fill")
                        .foregroundColor(sensorHub.latestFrame.maxPressure > 0.05 ? .cyan : .secondary)
                    Text("Сила \(Int((sensorHub.latestFrame.maxPressure * 100).rounded()))%")
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 68, alignment: .leading)
                    if let lid = sensorHub.latestFrame.lidDeg {
                        Text("Кришка \(Int(lid.rounded()))°")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Text("Нахил \(Int(sensorHub.latestFrame.rollDeg.rounded()))°")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(abs(sensorHub.latestFrame.rollDeg) > 6 ? .mint : .secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                Button(controller.externalTrackpad ? "External: ON" : "Built-in") {
                    controller.toggleExternal()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.25))

            Divider()

            ScrollView {
                Group {
                    switch selectedTab {
                    case .engines:
                        EnginesDeckTab(controller: controller, sensorHub: sensorHub)
                    case .companion:
                        CompanionDeckTab(controller: controller, sensorHub: sensorHub, companion: companion)
                    case .lab:
                        BotLabDeckTab(controller: controller, sensorHub: sensorHub, lab: lab)
                    case .tuner:
                        TunerMixerTab(controller: controller)
                    }
                }
                .padding(16)
            }
        }
    }

    private func switchTab(_ newTab: DeckTab) {
        switch newTab {
        case .engines, .tuner:
            if controller.activeMode == .companion { companion.deactivate() }
            if controller.activeMode == .lab { lab.deactivate() }
            controller.switchMode(.engine)
        case .companion:
            if controller.activeMode == .lab { lab.deactivate() }
            controller.switchMode(.companion)
            if let lease = controller.acquireExternalLease(for: .companion) {
                companion.activate(lease: lease)
            }
        case .lab:
            if controller.activeMode == .companion { companion.deactivate() }
            controller.switchMode(.lab)
            if let lease = controller.acquireExternalLease(for: .lab) {
                lab.activate(lease: lease)
            }
        }
    }
}

// MARK: - Tab 1: Engines & Gearbox

private struct EnginesDeckTab: View {
    @ObservedObject var controller: HapticDeckController
    @ObservedObject var sensorHub: SensorHub
    @State private var selectedCategory: EngineCategory? = nil
    @State private var pedalHeld = false

    private var visibleEngines: [EngineProfile] {
        guard let cat = selectedCategory else { return allEngines }
        return allEngines.filter { $0.category == cat }
    }

    private var rpmRatio: Double {
        let maxRpm = max(2000.0, controller.selectedEngine.maxRpm - 450.0)
        return min(1.0, max(0.0, (Double(controller.liveRpm) - 450.0) / maxRpm))
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                HStack(spacing: 8) {
                    Circle()
                        .fill(controller.running ? Color.orange : Color.gray.opacity(0.5))
                        .frame(width: 10, height: 10)
                    Text("\(controller.selectedEngine.name) · \(controller.fsmState.rawValue)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Toggle("Auto CPU", isOn: Binding(
                    get: { controller.autoCpuEnabled },
                    set: { controller.setAutoCpuEnabled($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                Picker("Тиша", selection: Binding(
                    get: { controller.quietProfile },
                    set: { controller.setQuietProfile($0) }
                )) {
                    ForEach(QuietProfile.allCases, id: \.self) { p in
                        Text(p.rawValue).tag(p)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 135)
            }

            // Live Engine Canvas with Force Touch pad overlay (pressing canvas = Turbo Boost!)
            ZStack {
                EngineCanvasView(controller: controller)
                TrackpadPressureOverlay { _, pressure, down, isTap, _ in
                    sensorHub.updateAppKitPressure(down ? pressure : 0, stage: pressure > 0.65 ? 2 : (down ? 1 : 0))
                    controller.setBoostPressure(down ? pressure : 0)
                    if isTap && !controller.running {
                        controller.startEngine()
                    }
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text("Натисни сильніше на екран-панель (Force Touch) = Turbo Boost / Вихлоп (\(Int((controller.boostPressure * 100).rounded()))%)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.cyan.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .allowsHitTesting(false)
            }

            // Readouts + Gearbox
            HStack(spacing: 10) {
                ReadoutBox(title: "ТАХОМЕТР", value: "\(controller.running ? controller.liveRpm : 0)", unit: "RPM")
                ReadoutBox(title: "ЗВУК", value: "\(controller.running ? controller.liveHz : Int(controller.idleHz))", unit: "Hz")
                ReadoutBox(title: "ПЕРЕДАЧА", value: "G\(controller.liveGear)", unit: controller.autoShiftEnabled ? "AUTO" : "MAN")
                ReadoutBox(title: "ГАЗ / БУСТ", value: "\(Int((controller.gas * 100).rounded()))", unit: "+\(Int((controller.boostPressure * 100).rounded()))%")
            }

            // 24-segment RPM LED strip
            HStack(spacing: 3) {
                let lit = controller.running ? max(2, Int((rpmRatio * 24).rounded())) : 0
                ForEach(0..<24, id: \.self) { idx in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(idx < lit ? (idx >= 19 ? Color.red : idx >= 13 ? Color.orange : Color.green) : Color.white.opacity(0.08))
                        .frame(height: 8)
                }
            }

            // Ignition, Hold Gas, Blip, Gear paddles
            HStack(spacing: 8) {
                if controller.running && controller.fsmState != .stopping {
                    Button(action: { controller.stop() }) {
                        Label("СТОП", systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button(action: { controller.startEngine() }) {
                        Label("ЗАВЕСТИ (\(controller.selectedEngine.shortName))", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                }

                Text(pedalHeld ? "ГАЗ 100%!" : "ТРИМАЙ ГАЗ")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(pedalHeld ? Color.red : Color.white.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in
                                if !pedalHeld {
                                    pedalHeld = true
                                    controller.setGas(1.0)
                                    if !controller.running { controller.startEngine() }
                                }
                            }
                            .onEnded { _ in
                                pedalHeld = false
                                controller.setGas(0)
                            }
                    )

                Button(action: { controller.blip() }) {
                    Text("ПЕРЕГАЗОВКА")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)

                HStack(spacing: 4) {
                    Button("−G") { controller.shiftDown() }.buttonStyle(.bordered)
                    Button("+G") { controller.shiftUp() }.buttonStyle(.bordered)
                    Button(controller.autoShiftEnabled ? "Auto" : "Man") {
                        controller.setAutoShiftEnabled(!controller.autoShiftEnabled)
                    }
                    .buttonStyle(.bordered)
                    .tint(controller.autoShiftEnabled ? .green : .orange)
                }
            }

            if let err = controller.errorMessage {
                Text(err)
                    .font(.system(size: 12))
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.red.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            // Lid Angle & Sliders
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Idle (\(Int(controller.idleHz)) Hz)")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Button("−5") { controller.setIdleHz(controller.idleHz - 5) }.buttonStyle(.bordered).controlSize(.small)
                        Button("+5") { controller.setIdleHz(controller.idleHz + 5) }.buttonStyle(.bordered).controlSize(.small)
                    }
                    Slider(value: Binding(get: { controller.idleHz }, set: { controller.setIdleHz($0) }), in: 30...140, step: 1)
                    HStack(spacing: 6) {
                        ForEach([45, 54, 62, 88], id: \.self) { hz in
                            Button("\(hz) Hz") { controller.setIdleHz(Double(hz)) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
                .padding(12)
                .background(Color.white.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Газ (\(Int((controller.gas * 100).rounded()))%)")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Button("0%") { controller.setGas(0) }.buttonStyle(.bordered).controlSize(.small)
                    }
                    Slider(value: Binding(get: { controller.gas }, set: { controller.setGas($0) }), in: 0...1)
                    HStack(spacing: 6) {
                        Text("Кришка:")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Picker("Кришка", selection: $sensorHub.lidControlMode) {
                            ForEach(LidControlMode.allCases, id: \.self) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        if sensorHub.lidControlMode == .fixedThrottle {
                            Button("Нуль θ₀") { sensorHub.captureLidZero() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
                .padding(12)
                .background(Color.white.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            // Engine Garage
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Гараж двигунів (\(allEngines.count))")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("Всі") { selectedCategory = nil }
                        .buttonStyle(.bordered)
                        .tint(selectedCategory == nil ? .orange : .gray)
                        .controlSize(.small)
                    ForEach(EngineCategory.allCases, id: \.self) { cat in
                        Button(cat.rawValue) { selectedCategory = cat }
                            .buttonStyle(.bordered)
                            .tint(selectedCategory == cat ? .orange : .gray)
                            .controlSize(.small)
                    }
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8)], spacing: 8) {
                    ForEach(visibleEngines) { item in
                        let isSelected = item.id == controller.selectedEngine.id
                        Button(action: { controller.selectEngine(item) }) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                    Spacer()
                                    Text(item.layout == .rotary ? "ROT" : "\(item.layout.rawValue.uppercased())\(item.cylinders)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                Text(item.intervalLabel).font(.system(size: 10, design: .monospaced)).foregroundColor(.orange).lineLimit(1)
                                Text(item.specNote).font(.system(size: 10)).foregroundColor(.secondary).lineLimit(1)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(isSelected ? Color.orange.opacity(0.18) : Color.white.opacity(0.04))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(isSelected ? Color.orange : Color.white.opacity(0.08), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.03))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }
}

// MARK: - Tab 2: WALL·E & EVE Companion

private struct CompanionDeckTab: View {
    @ObservedObject var controller: HapticDeckController
    @ObservedObject var sensorHub: SensorHub
    @ObservedObject var companion: CompanionMode

    private let showcaseButtons: [(String, String)] = [
        ("Пробудження", "wake"),
        ("Сканер", "scan"),
        ("Сміх EVE", "giggle"),
        ("Мурчання", "purr"),
        ("«Wall-eee!»", "callWalle"),
        ("«Eee-vaa»", "intro"),
        ("Плазма ★", "plasma"),
        ("Whirr-click", "whirr"),
        ("«Woooaah»", "wooaah"),
        ("Прес кубика", "compact"),
        ("«Ta-da!»", "tada"),
        ("Зарядка Chime", "chime"),
    ]

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Picker("Персонаж", selection: Binding(
                    get: { companion.character },
                    set: { companion.setCharacter($0) }
                )) {
                    ForEach(CompanionCharacter.allCases, id: \.self) { ch in
                        Text(ch.rawValue).tag(ch)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 280)

                Spacer()
                Text("Стан: \(companion.lastUtteranceName)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(.cyan)
                Toggle("Mute", isOn: $companion.muted).toggleStyle(.switch).controlSize(.small)
            }

            // Interactive Eyes Canvas with built-in Force Touch Pressure Overlay
            EyesCanvasView(companion: companion)
                .frame(height: 250)
            .overlay(alignment: .bottomLeading) {
                Text("Гладь трекпад / натискай із силою (Force Touch): легкий дотик = мурчання/фокус, сильний = сміх / плазма EVE або прес кубика WALL·E")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white.opacity(0.65))
                    .padding(10)
                    .allowsHitTesting(false)
            }

            HStack(spacing: 10) {
                ReadoutBox(title: "EVE TRUST", value: String(format: "%.2f", companion.eveMood.trust), unit: "val \(String(format: "%.1f", companion.eveMood.valence))")
                ReadoutBox(title: "WALL·E TRUST", value: String(format: "%.2f", companion.walleMood.trust), unit: "aro \(String(format: "%.1f", companion.walleMood.arousal))")
                ReadoutBox(title: "СИЛА НАТИСКУ", value: "\(Int((companion.maxPressure * 100).rounded()))", unit: "%")
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], spacing: 8) {
                ForEach(showcaseButtons, id: \.1) { title, key in
                    Button(title) { companion.triggerShowcase(key) }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                }
                Button("Тримання за руки ✦") { companion.handle(event: .handHold(pressure: 0.7)) }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                Button("Трясіння / Переляк") { companion.handle(event: .shake) }
                    .buttonStyle(.bordered)
                    .tint(.orange)
            }
        }
    }
}

// MARK: - Tab 3: BotLab

private struct BotLabDeckTab: View {
    @ObservedObject var controller: HapticDeckController
    @ObservedObject var sensorHub: SensorHub
    @ObservedObject var lab: BotLabEngine

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Picker("Режим BotLab", selection: Binding(
                    get: { lab.kind },
                    set: { lab.selectMode($0) }
                )) {
                    ForEach(BotLabKind.allCases) { k in
                        Text(k.rawValue).tag(k)
                    }
                }
                .labelsHidden()
                Spacer()
                Button("Скинути") { lab.resetCurrentMode() }.buttonStyle(.bordered).controlSize(.small)
                Toggle("Mute", isOn: $lab.muted).toggleStyle(.switch).controlSize(.small)
            }

            LabCanvasView(lab: lab)
                .frame(height: 270)

            HStack(spacing: 10) {
                ReadoutBox(title: "РЕЖИМ", value: lab.snapshot.primaryMetric.isEmpty ? "—" : lab.snapshot.primaryMetric, unit: "")
                ReadoutBox(title: "ДЕТАЛІ", value: lab.snapshot.secondaryMetric.isEmpty ? "—" : lab.snapshot.secondaryMetric, unit: "")
                ReadoutBox(title: "FORCE TOUCH", value: "\(Int((lab.snapshot.pressure * 100).rounded()))", unit: "%")
            }

            if lab.kind == .typewriter {
                Button("Симулювати удар клавіші (сила залежить від Force Touch)") {
                    lab.triggerTypewriterStroke(pressure: max(0.35, sensorHub.latestFrame.maxPressure))
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }
        }
    }
}

// MARK: - Tab 4: 7-Band Mixer & Sound Presets

private struct TunerMixerTab: View {
    @ObservedObject var controller: HapticDeckController

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("7-смуговий мікшер (чесний бюджет 100%, без автопідсилення при Mute)")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Toggle("2с A/B петля", isOn: Binding(
                    get: { controller.mixerSettings.abLoopActive },
                    set: { controller.setABLoopActive($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            VStack(spacing: 8) {
                HStack {
                    Text("Master (\(Int((controller.mixerSettings.master * 100).rounded()))%)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .frame(width: 140, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { controller.mixerSettings.master },
                            set: { v in
                                var s = controller.mixerSettings
                                s.master = v
                                controller.updateMixerSettings(s)
                            }
                        ),
                        in: 0...1
                    )
                }

                ForEach(MixerBand.allCases) { band in
                    let cfg = controller.mixerSettings.bands[band] ?? MixerBandConfig()
                    HStack(spacing: 8) {
                        Text(band.rawValue)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .frame(width: 85, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { cfg.gain },
                                set: { controller.setBandGain(band, gain: $0) }
                            ),
                            in: 0...1.5
                        )
                        Text("\(Int((cfg.gain * 100).rounded()))%")
                            .font(.system(size: 11, design: .monospaced))
                            .frame(width: 44, alignment: .trailing)
                        Button(cfg.muted ? "Muted" : "Mute") {
                            controller.setBandMuted(band, muted: !cfg.muted)
                        }
                        .buttonStyle(.bordered)
                        .tint(cfg.muted ? .red : .gray)
                        .controlSize(.small)

                        Button("Solo") {
                            controller.setBandSolo(band, solo: !cfg.solo)
                        }
                        .buttonStyle(.bordered)
                        .tint(cfg.solo ? .orange : .gray)
                        .controlSize(.small)
                    }
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // Band-pass & Resonance toggles
            HStack(spacing: 12) {
                VStack(alignment: .leading) {
                    Text("Фільтр смуги: \(Int(controller.mixerSettings.bandPassMinHz))–\(Int(controller.mixerSettings.bandPassMaxHz)) Hz")
                        .font(.system(size: 12, weight: .semibold))
                    HStack {
                        Text("Min")
                        Slider(value: Binding(
                            get: { controller.mixerSettings.bandPassMinHz },
                            set: { v in
                                var s = controller.mixerSettings
                                s.bandPassMinHz = min(v, s.bandPassMaxHz - 100)
                                controller.updateMixerSettings(s)
                            }
                        ), in: 30...900)
                        Text("Max")
                        Slider(value: Binding(
                            get: { controller.mixerSettings.bandPassMaxHz },
                            set: { v in
                                var s = controller.mixerSettings
                                s.bandPassMaxHz = max(v, s.bandPassMinHz + 200)
                                controller.updateMixerSettings(s)
                            }
                        ), in: 700...3600)
                    }
                }
                .padding(12)
                .background(Color.white.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Оминати мертві ноти (1047–1109, 1661, 2093)", isOn: Binding(
                        get: { controller.mixerSettings.avoidDeadSpots },
                        set: { v in
                            var s = controller.mixerSettings
                            s.avoidDeadSpots = v
                            controller.updateMixerSettings(s)
                        }
                    ))
                    Toggle("Ціле число періодів у пакеті (без клацань)", isOn: Binding(
                        get: { controller.mixerSettings.integerPeriodPackets },
                        set: { v in
                            var s = controller.mixerSettings
                            s.integerPeriodPackets = v
                            controller.updateMixerSettings(s)
                        }
                    ))
                }
                .padding(12)
                .background(Color.white.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            // Classic presets
            HStack(spacing: 8) {
                Text("Інші звуки:")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                ForEach(SoundPreset.allCases, id: \.self) { preset in
                    Button(preset.rawValue) { controller.playPreset(preset) }
                        .buttonStyle(.bordered)
                }
                Spacer()
            }
        }
    }
}

private struct ReadoutBox: View {
    let title: String
    let value: String
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
