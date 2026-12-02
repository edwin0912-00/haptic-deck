import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var controller: HapticDeckController
    @ObservedObject var sensorHub: SensorHub
    @ObservedObject var companion: CompanionMode
    @Environment(\.openWindow) private var openWindow

    var onSwitchTab: (DeckTab) -> Void

    private var statusHeadline: String {
        if controller.environmentMuted {
            return "Тиша (Мікрофон / Закрита кришка)"
        }
        switch controller.fsmState {
        case .offManual:
            return "Вимкнено · CPU \(Int((controller.cpuLoad * 100).rounded()))%"
        case .parkedAuto:
            return "Припарковано · CPU \(Int((controller.cpuLoad * 100).rounded()))%"
        case .cranking:
            return "Стартер крутить…"
        case .ignition:
            return "Запалювання!"
        case .catchRev, .warmUp:
            return "Прогрів · \(controller.liveRpm) RPM"
        case .stopping:
            return "Глушиться… · \(controller.liveRpm) RPM"
        case .runningIdle, .runningLight, .runningCruise, .runningPull:
            return "\(controller.fsmState.rawValue) · \(controller.liveRpm) RPM · G\(controller.liveGear)"
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            // Single-line live telemetry status
            HStack(spacing: 8) {
                Circle()
                    .fill(controller.running ? Color.orange : (controller.fsmState == .parkedAuto ? Color.yellow : Color.gray))
                    .frame(width: 8, height: 8)
                Text(statusHeadline)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                Spacer()
                Text("\(controller.liveHz) Hz")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            // Live mini engine visual (only animates while popover is open)
            EngineCanvasView(controller: controller, compact: true)

            // Primary 3 controls: Start/Stop, Auto CPU, Open Full Window
            HStack(spacing: 8) {
                Button(action: {
                    if controller.running && controller.fsmState != .stopping {
                        controller.stop()
                    } else {
                        controller.switchMode(.engine)
                        controller.startEngine()
                    }
                }) {
                    Label(
                        controller.running ? "Стоп" : "Завести",
                        systemImage: controller.running ? "stop.fill" : "play.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.running ? .red : .orange)

                Button(action: {
                    controller.setAutoCpuEnabled(!controller.autoCpuEnabled)
                }) {
                    Label("Auto CPU", systemImage: "cpu")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(controller.autoCpuEnabled ? .green : .gray)

                Button(action: {
                    controller.blip()
                }) {
                    Text("Газ!")
                }
                .buttonStyle(.bordered)
            }

            // Quiet profile + Engine quick pick
            HStack(spacing: 8) {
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

                Picker("Двигун", selection: Binding(
                    get: { controller.selectedEngine.id },
                    set: { id in
                        if let eng = allEngines.first(where: { $0.id == id }) {
                            controller.selectEngine(eng)
                        }
                    }
                )) {
                    ForEach(allEngines) { eng in
                        Text(eng.shortName).tag(eng.id)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }

            // Quick actions: Tuner, WALL·E & EVE, Full Window
            HStack(spacing: 8) {
                Button("Тюнер / Мікшер") {
                    onSwitchTab(.tuner)
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("EVE & WALL·E") {
                    onSwitchTab(.companion)
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("Табло ↗") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 344)
        .preferredColorScheme(.dark)
    }
}
