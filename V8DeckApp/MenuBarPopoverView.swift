import AppKit
import SwiftUI

// MARK: - Minimalist Top-Right Menu Bar Popover

private enum PopoverFocus {
    case living, engine, companion, quiet
}

struct MenuBarPopoverView: View {
    @ObservedObject var controller: HapticDeckController
    @ObservedObject var sensorHub: SensorHub
    @ObservedObject var companion: CompanionMode
    @ObservedObject var lab: BotLabEngine
    @ObservedObject var living: LivingDeskEngine
    @Binding var menuBarOnly: Bool
    var onSwitchTab: (DeckTab) -> Void
    var onApplyMenuBarPolicy: (Bool) -> Void

    @Environment(\.openWindow) private var openWindow

    private var activeFocus: PopoverFocus {
        if living.quietMuted { return .quiet }
        if controller.running || controller.activeMode == .engine && controller.fsmState != .offManual && controller.fsmState != .parkedAuto {
            return .engine
        }
        if controller.activeMode == .companion { return .companion }
        return living.enabled ? .living : .quiet
    }

    private var statusAccent: Color {
        switch activeFocus {
        case .engine: return .orange
        case .companion: return .cyan
        case .quiet: return .gray
        case .living:
            if case .awaitingChallenge = living.duelPhase { return .yellow }
            if living.silencedReason != nil { return .gray }
            return .mint
        }
    }

    private var headerTitle: String {
        switch activeFocus {
        case .engine:
            return "\(controller.selectedEngine.shortName) · \(controller.running ? controller.liveRpm : 0) RPM"
        case .companion:
            return "Бот · \(companion.eyeCue.character.rawValue)"
        case .quiet:
            return "Тиша · Пауза"
        case .living:
            return living.duelStreak > 0 ? "Ритм-дуель · Серія ×\(living.duelStreak)" : "Живий трекпад"
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            headerCard
            modeBar

            switch activeFocus {
            case .engine:
                engineStrip
            case .companion:
                companionStrip
            case .living, .quiet:
                livingStrip
            }

            Divider().opacity(0.25)
            footerStrip
        }
        .padding(14)
        .frame(width: 316)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.96))
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var headerCard: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(statusAccent.opacity(0.22))
                    .frame(width: 28, height: 28)
                Circle()
                    .fill(statusAccent)
                    .frame(width: 9, height: 9)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(headerTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(living.silencedReason ?? (activeFocus == .engine ? "\(controller.fsmState.rawValue) · G\(controller.liveGear) · \(controller.liveHz) Hz" : living.statusText))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            // 4-Beat Reactive Visual Strip
            HStack(spacing: 4) {
                ForEach(0..<4, id: \.self) { idx in
                    let lit = idx < living.beatDots.count && living.beatDots[idx]
                    RoundedRectangle(cornerRadius: 2)
                        .fill(lit ? statusAccent : Color.white.opacity(0.14))
                        .frame(width: 5, height: lit ? 16 : 9)
                        .animation(.easeOut(duration: 0.12), value: lit)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.06))
            .clipShape(Capsule())
        }
    }

    // MARK: - Mode Switcher

    private var modeBar: some View {
        HStack(spacing: 5) {
            modePill("Живий", icon: "waveform", active: activeFocus == .living) {
                if controller.running { controller.stop() }
                if controller.activeMode == .companion { companion.deactivate() }
                if controller.activeMode == .lab { lab.deactivate() }
                controller.switchMode(.engine)
                living.quietMuted = false
                living.enabled = true
            }
            modePill("Двигун", icon: "flame.fill", active: activeFocus == .engine) {
                if controller.activeMode == .companion { companion.deactivate() }
                if controller.activeMode == .lab { lab.deactivate() }
                living.quietMuted = false
                controller.switchMode(.engine)
                if !controller.running { controller.startEngine() }
            }
            modePill("Бот", icon: "eye.fill", active: activeFocus == .companion) {
                if controller.running { controller.stop() }
                if controller.activeMode == .lab { lab.deactivate() }
                living.quietMuted = false
                controller.switchMode(.companion)
                if let lease = controller.acquireExternalLease(for: .companion) {
                    companion.activate(lease: lease)
                }
            }
            modePill("Тиша", icon: "moon.fill", active: activeFocus == .quiet) {
                if controller.running { controller.stop() }
                if controller.activeMode == .companion { companion.deactivate() }
                if controller.activeMode == .lab { lab.deactivate() }
                living.quietMuted.toggle()
            }
        }
    }

    private func modePill(_ title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(active ? statusAccent.opacity(0.22) : Color.white.opacity(0.06))
            .foregroundColor(active ? statusAccent : .secondary)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(active ? statusAccent.opacity(0.65) : Color.clear, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Living Strip (Minimal 2x2 Everyday Tiles + Rhythm Call)

    private var livingStrip: some View {
        VStack(spacing: 10) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                featureTile(
                    title: "Ритм-дуель",
                    subtitle: living.duelPhase.label,
                    icon: "hand.point.up.braille.fill",
                    accent: .yellow,
                    on: living.knockDuelEnabled
                ) {
                    living.knockDuelEnabled.toggle()
                    living.quietMuted = false
                    living.enabled = true
                }

                let lidText = sensorHub.latestFrame.lidDeg.map { "\(Int($0.rounded()))° · 10° крок" } ?? "Крок 10° / відкриття"
                featureTile(
                    title: "Кришка",
                    subtitle: lidText,
                    icon: "laptopcomputer",
                    accent: .cyan,
                    on: living.hingeFeelEnabled
                ) {
                    living.hingeFeelEnabled.toggle()
                    living.quietMuted = false
                    living.enabled = true
                }

                featureTile(
                    title: "Клац-відгук",
                    subtitle: "Текстура: \(living.clickTexture.rawValue)",
                    icon: "cursorarrow.click.2",
                    accent: .mint,
                    on: living.clickEchoEnabled
                ) {
                    living.clickEchoEnabled.toggle()
                    living.quietMuted = false
                    living.enabled = true
                }

                featureTile(
                    title: "Авто-реакції",
                    subtitle: controller.autoCpuEnabled ? "CPU + MagSafe" : "MagSafe + Сон",
                    icon: "bolt.heart.fill",
                    accent: .indigo,
                    on: living.autoAmbientEnabled || controller.autoCpuEnabled
                ) {
                    let next = !(living.autoAmbientEnabled || controller.autoCpuEnabled)
                    living.autoAmbientEnabled = next
                    controller.setAutoCpuEnabled(next)
                    living.quietMuted = false
                }
            }

            // Click texture + Launch knock challenge row
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(ClickTexture.allCases) { tex in
                        let sel = living.clickTexture == tex
                        Button(tex.rawValue) {
                            living.previewClickTexture(tex)
                        }
                        .font(.system(size: 10, weight: sel ? .semibold : .regular))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(sel ? Color.mint.opacity(0.22) : Color.clear)
                        .foregroundColor(sel ? .mint : .secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                Spacer(minLength: 4)

                Button(action: {
                    living.quietMuted = false
                    living.enabled = true
                    living.knockDuelEnabled = true
                    living.launchChallenge()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                        Text("Виклик")
                            .lineLimit(1)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .tint(.yellow)
                .foregroundColor(.black)
                .controlSize(.small)

                if living.duelStreak > 0 {
                    Button(action: { living.resetDuel() }) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Скинути серію дуелі")
                }
            }
        }
    }

    private func featureTile(
        title: String,
        subtitle: String,
        icon: String,
        accent: Color,
        on: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(on && !living.quietMuted ? accent : .secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(on && !living.quietMuted ? accent.opacity(0.11) : Color.white.opacity(0.04))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(on && !living.quietMuted ? accent.opacity(0.35) : Color.white.opacity(0.08), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Engine Compact Strip

    private var engineStrip: some View {
        VStack(spacing: 9) {
            EngineCanvasView(controller: controller, compact: true)
                .frame(height: 102)
                .clipShape(RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 6) {
                Button(controller.running && controller.fsmState != .stopping ? "Стоп" : "Старт") {
                    controller.running && controller.fsmState != .stopping ? controller.stop() : controller.startEngine()
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.running ? .red : .orange)
                .controlSize(.small)

                Button("Газ") { controller.blip() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                Picker("Двигун", selection: Binding(
                    get: { controller.selectedEngine.id },
                    set: { id in
                        if let e = allEngines.first(where: { $0.id == id }) { controller.selectEngine(e) }
                    }
                )) {
                    ForEach(allEngines) { eng in
                        Text(eng.shortName).tag(eng.id)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }
        }
    }

    // MARK: - Companion Compact Strip

    private var companionStrip: some View {
        VStack(spacing: 9) {
            EyesCanvasView(companion: companion)
                .frame(height: 112)
                .clipShape(RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 6) {
                Picker("Персонаж", selection: Binding(
                    get: { companion.character },
                    set: { companion.setCharacter($0) }
                )) {
                    ForEach(CompanionCharacter.allCases, id: \.self) { ch in
                        Text(ch.rawValue).tag(ch)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)

                Button("Привіт ✦") { companion.triggerShowcase("wake") }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Footer

    private var footerStrip: some View {
        HStack(spacing: 6) {
            Picker("Гучність", selection: Binding(
                get: { controller.quietProfile },
                set: { controller.setQuietProfile($0) }
            )) {
                Text("Офіс").tag(QuietProfile.office)
                Text("Станд.").tag(QuietProfile.garage)
                Text("Макс").tag(QuietProfile.lap)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.mini)
            .frame(width: 136)

            Spacer()

            Button(action: {
                menuBarOnly.toggle()
                onApplyMenuBarPolicy(menuBarOnly)
            }) {
                Image(systemName: menuBarOnly ? "menubar.rectangle" : "dock.rectangle")
                    .font(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(menuBarOnly ? "Тільки меню-бар (сховати з Dock)" : "Показувати в Dock")

            Button("Студія ↗") {
                onSwitchTab(.engines)
                onApplyMenuBarPolicy(false)
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(action: { NSApplication.shared.terminate(nil) }) {
                Image(systemName: "power")
                    .font(.system(size: 10))
            }
            .buttonStyle(.borderless)
            .foregroundColor(.secondary)
            .help("Вийти з V8 Deck")
        }
    }
}
