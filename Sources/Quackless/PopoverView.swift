import AppKit
#if canImport(Sparkle)
import Combine
#endif
import QuacklessCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MenuBarModel: ObservableObject {
    @Published private(set) var status: Status
    @Published private(set) var activePhysicalMicUID: String?
    @Published private(set) var telemetryEnabled: Bool
    #if canImport(Sparkle)
    @Published private(set) var canCheckForUpdates = false
    private let performCheckForUpdates: () -> Void
    private var updaterCancellable: AnyCancellable?
    #endif
    private let agent: Agent
    private let pulse: AppPulse
    private let presentFeedback: (String?) -> Void
    private var iconCache: [String: NSImage] = [:]
    private var nameCache: [String: String] = [:]

    #if canImport(Sparkle)
    init(
        agent: Agent,
        pulse: AppPulse = .shared,
        updater: AppUpdater? = nil,
        presentFeedback: @escaping (String?) -> Void = { _ in },
        performCheckForUpdates: @escaping () -> Void = {}
    ) {
        self.agent = agent
        self.pulse = pulse
        self.presentFeedback = presentFeedback
        self.performCheckForUpdates = performCheckForUpdates
        self.status = agent.status()
        self.activePhysicalMicUID = agent.activePhysicalMicUID
        self.telemetryEnabled = pulse.isTelemetryEnabled
        if let updater {
            self.canCheckForUpdates = updater.canCheckForUpdates
            self.updaterCancellable = updater.$canCheckForUpdates
                .sink { [weak self] canCheck in
                    self?.canCheckForUpdates = canCheck
                }
        }
    }
    #else
    init(agent: Agent, pulse: AppPulse = .shared, presentFeedback: @escaping (String?) -> Void = { _ in }) {
        self.agent = agent
        self.pulse = pulse
        self.presentFeedback = presentFeedback
        self.status = agent.status()
        self.activePhysicalMicUID = agent.activePhysicalMicUID
        self.telemetryEnabled = pulse.isTelemetryEnabled
    }
    #endif

    func refresh() {
        status = agent.status()
        activePhysicalMicUID = agent.activePhysicalMicUID
        telemetryEnabled = pulse.isTelemetryEnabled
    }

    func setTelemetryEnabled(_ enabled: Bool) {
        pulse.isTelemetryEnabled = enabled
        telemetryEnabled = enabled
        if enabled {
            pulse.recordDailyActiveIfNeeded()
            agent.refreshTelemetryState()
        }
    }

    func openFeedback(errorContext: String? = nil) {
        presentFeedback(errorContext)
    }

    #if canImport(Sparkle)
    func checkForUpdates() {
        performCheckForUpdates()
    }
    #endif

    func send(_ request: Request) {
        status = agent.handle(request)
        activePhysicalMicUID = agent.activePhysicalMicUID
    }

    func resetAllAppVolumes() {
        for app in status.apps where app.custom {
            status = agent.handle(Request(resetAppVolume: app.bundleID))
        }
        activePhysicalMicUID = agent.activePhysicalMicUID
    }

    func appName(for bundleID: String) -> String {
        if let cached = nameCache[bundleID] { return cached }
        let normalized = AppIdentity.normalize(bundleID)
        for id in [normalized, bundleID] where !id.isEmpty {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                let name = url.deletingPathExtension().lastPathComponent
                nameCache[bundleID] = name
                return name
            }
        }
        let fallback = normalized.split(separator: ".").last.map(String.init) ?? bundleID
        nameCache[bundleID] = fallback
        return fallback
    }

    func appIcon(for bundleID: String) -> NSImage {
        if let cached = iconCache[bundleID] { return cached }
        let normalized = AppIdentity.normalize(bundleID)
        let image: NSImage
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: normalized)
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            image = NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) ?? NSImage()
        }
        image.size = NSSize(width: 20, height: 20)
        iconCache[bundleID] = image
        return image
    }

    func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
    }

    func openMicPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    func pickDictationApp() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Dictation App"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url,
           let bundleID = Bundle(url: url)?.bundleIdentifier {
            send(Request(addDictationApp: bundleID))
        }
    }

    func quit() {
        NSApp.terminate(nil)
    }
}

struct PopoverView: View {
    @ObservedObject var model: MenuBarModel
    @State private var showOutputs = true
    @State private var showInputs = false
    @State private var showPrivacy = false

    private var status: Status { model.status }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    permissionBanners
                    if status.outputVolume != nil {
                        masterVolumeSection
                    }
                    appsSection
                    devicesSection
                    microphoneControlsSection
                    privacySection
                }
                .padding(14)
            }
            .frame(minHeight: 360, idealHeight: 440, maxHeight: 520)
            Divider()
            footerSection
        }
        .frame(width: 344)
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Quackless")
                        .font(.system(size: 13, weight: .semibold))
                    Text(statusSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            HStack(spacing: 6) {
                Text("Anti-Ducking")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: { status.mode },
                    set: { model.send(Request(mode: $0)) }
                )) {
                    Text("Off").tag(Mode.off)
                    Text("Calls").tag(Mode.calls)
                    Text("Always").tag(Mode.always)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 196)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var permissionBanners: some View {
        if status.permission == .denied || status.permission == .undecided {
            WarningBanner(
                message: "Allow System Audio Recording for call protection and per-app volume.",
                buttonTitle: "Open Settings",
                action: model.openPrivacySettings,
                secondaryButtonTitle: status.permission == .denied ? "Report Error" : nil,
                secondaryAction: status.permission == .denied
                    ? { model.openFeedback(errorContext: "System Audio Recording permission denied") }
                    : nil
            )
        } else if status.permission == .unavailable {
            WarningBanner(
                message: "System Audio Recording is not available on this macOS version.",
                buttonTitle: "Report Error",
                action: { model.openFeedback(errorContext: "System Audio Recording permission unavailable") }
            )
        }
        if status.dictationMute, status.micPermission == .denied || status.micPermission == .undecided {
            WarningBanner(
                message: "Allow Microphone access to mute calls while dictating.",
                buttonTitle: "Open Settings",
                action: model.openMicPrivacySettings,
                secondaryButtonTitle: status.micPermission == .denied ? "Report Error" : nil,
                secondaryAction: status.micPermission == .denied
                    ? { model.openFeedback(errorContext: "Microphone permission denied") }
                    : nil
            )
        }
        if let error = status.error {
            WarningBanner(
                message: error,
                buttonTitle: "Report Error",
                action: { model.openFeedback(errorContext: error) }
            )
        }
        if status.dictationMute, let dictationError = status.dictationError {
            WarningBanner(
                message: dictationError,
                buttonTitle: "Report Error",
                action: { model.openFeedback(errorContext: dictationError) }
            )
        }
    }

    private var masterVolumeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("OUTPUT VOLUME")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let output = status.output {
                    Text(output)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            HStack(spacing: 8) {
                Button {
                    model.send(Request(setOutputMuted: !(status.outputMuted ?? false)))
                } label: {
                    Image(systemName: (status.outputMuted ?? false) ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 12))
                        .frame(width: 18)
                        .foregroundStyle((status.outputMuted ?? false) ? .orange : .primary)
                }
                .buttonStyle(.plain)

                Slider(
                    value: Binding(
                        get: { (status.outputMuted ?? false) ? 0 : (status.outputVolume ?? 1) },
                        set: { model.send(Request(setOutputVolume: $0)) }
                    ),
                    in: 0...1
                )
                .controlSize(.small)

                Text("\(Int(((status.outputMuted ?? false) ? 0 : (status.outputVolume ?? 0)) * 100))%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
        }
    }

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("APPS")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if status.apps.contains(where: \.custom) {
                    Button("Reset All") { model.resetAllAppVolumes() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            if status.apps.isEmpty {
                Text("No apps playing audio right now")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach(status.apps, id: \.bundleID) { app in
                        AppVolumeRow(
                            app: app,
                            name: model.appName(for: app.bundleID),
                            icon: model.appIcon(for: app.bundleID),
                            onVolumeChange: { volume in
                                model.send(Request(setAppVolume: AppVolumeUpdate(app: app.bundleID, volume: volume, muted: false)))
                            },
                            onToggleMute: {
                                model.send(Request(setAppVolume: AppVolumeUpdate(app: app.bundleID, muted: !app.muted)))
                            },
                            onReset: {
                                model.send(Request(resetAppVolume: app.bundleID))
                            }
                        )
                    }
                }
            }
        }
    }

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureSectionHeader(title: "OUTPUT DEVICES", subtitle: status.output, isExpanded: $showOutputs)
            if showOutputs {
                VStack(spacing: 2) {
                    ForEach(status.outputs, id: \.uid) { device in
                        DeviceRow(
                            name: device.name,
                            icon: device.isBluetooth ? "headphones" : "speaker.wave.2",
                            selected: device.isDefault,
                            badge: nil
                        ) {
                            model.send(Request(setOutput: device.uid))
                        }
                    }
                }
            }

            let routingVirtual = status.dictationMute && status.micDriverInstalled && status.micPermission == .granted
            let shownInputs = routingVirtual ? status.inputs.filter { !$0.isVirtual } : status.inputs
            let activeMicName = routingVirtual
                ? shownInputs.first(where: { $0.uid == model.activePhysicalMicUID })?.name ?? status.input
                : status.input

            DisclosureSectionHeader(title: "INPUT DEVICES", subtitle: activeMicName, isExpanded: $showInputs)
            if showInputs {
                VStack(spacing: 2) {
                    ForEach(shownInputs, id: \.uid) { device in
                        let isSelected = routingVirtual ? (device.uid == model.activePhysicalMicUID) : device.isDefault
                        DeviceRow(
                            name: device.name,
                            icon: device.isBluetooth ? "airpodsmax" : "mic",
                            selected: isSelected,
                            badge: (routingVirtual && isSelected) ? "via Quackless" : nil
                        ) {
                            model.send(Request(setInput: device.uid))
                        }
                    }
                }
            }
        }
    }

    private var microphoneControlsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MICROPHONE")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)

            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Lock to Mac Microphone")
                        .font(.system(size: 12))
                    Text("Keep Bluetooth headphones in high-quality stereo")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(
                    get: { status.micLock },
                    set: { model.send(Request(micLock: $0)) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Mute Calls While Dictating")
                        .font(.system(size: 12))
                    Text(status.dictationMuting ? "Muting calls now" : "Silences calls while a dictation app records")
                        .font(.system(size: 10))
                        .foregroundStyle(status.dictationMuting ? .green : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(
                    get: { status.dictationMute },
                    set: { model.send(Request(dictationMute: $0)) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            if status.dictationMute {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Built-in: Superwhisper, Wispr Flow, MacWhisper, VoiceInk, Spokenly & more")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Button("Add App…") { model.pickDictationApp() }
                            .controlSize(.mini)
                    }
                    if !status.dictationApps.isEmpty {
                        ForEach(status.dictationApps, id: \.self) { bundleID in
                            HStack(spacing: 6) {
                                Image(nsImage: model.appIcon(for: bundleID))
                                    .resizable()
                                    .frame(width: 14, height: 14)
                                Text(model.appName(for: bundleID))
                                    .font(.system(size: 11))
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    model.send(Request(removeDictationApp: bundleID))
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureSectionHeader(
                title: "PRIVACY & DIAGNOSTICS",
                subtitle: model.telemetryEnabled ? "On" : "Off",
                isExpanded: $showPrivacy
            )
            if showPrivacy {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Share anonymous stats & errors")
                            .font(.system(size: 12))
                        Text("Off by default. Sends version, feature counts, and redacted errors with a daily rotating ID. Never app names, devices, or audio.")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { model.telemetryEnabled },
                        set: { model.setTelemetryEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }
            }
        }
    }

    private var footerSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Toggle("Open at Login", isOn: Binding(
                    get: { status.openAtLogin },
                    set: { model.send(Request(openAtLogin: $0)) }
                ))
                .toggleStyle(.checkbox)
                .font(.system(size: 11))

                Spacer()

                Button("Hide Icon") { model.send(Request(menuIcon: false)) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button("Send Feedback…") { model.openFeedback() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                #if canImport(Sparkle)
                Button("Check for Updates…") { model.checkForUpdates() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .disabled(!model.canCheckForUpdates)
                #endif

                Spacer()

                Button("Quit") { model.quit() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusColor: Color {
        if hasProblem { return .orange }
        if status.dictationMuting || status.protecting { return .green }
        if status.mode == .off && !status.dictationMute { return .secondary }
        return .blue
    }

    private var hasProblem: Bool {
        if status.dictationMute && (!status.micDriverInstalled || status.micPermission != .granted || status.dictationError != nil) {
            return true
        }
        if status.mode != .off && (status.permission != .granted || status.error != nil) {
            return true
        }
        return false
    }

    private var statusSubtitle: String {
        if status.dictationMuting { return "Muting call while dictating" }
        if status.protecting {
            let names = status.callApps.map { model.appName(for: $0) }
            return names.isEmpty ? "Protecting audio" : "Protecting \(names.joined(separator: ", ")) call"
        }
        if status.mode == .off && !status.dictationMute { return "Protection is off" }
        if hasProblem { return "Action needed" }
        return "Ready for your next call"
    }
}

private struct AppVolumeRow: View {
    let app: AppAudioState
    let name: String
    let icon: NSImage
    let onVolumeChange: (Double) -> Void
    let onToggleMute: () -> Void
    let onReset: () -> Void

    private var percent: Int {
        app.muted ? 0 : Int((app.volume * 100).rounded())
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 18, height: 18)

                HStack(spacing: 5) {
                    Text(name)
                        .font(.system(size: 12, weight: app.playing ? .medium : .regular))
                        .foregroundStyle(app.playing ? .primary : .secondary)
                        .lineLimit(1)
                    if app.playing {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 5, height: 5)
                    }
                }

                Spacer()

                Button(action: onReset) {
                    Text("\(percent)%")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(percent > 100 ? .orange : (app.muted ? .secondary : .primary))
                        .frame(minWidth: 38, alignment: .trailing)
                }
                .buttonStyle(.plain)
                .help("Click to reset to 100%")
            }

            HStack(spacing: 8) {
                Button(action: onToggleMute) {
                    Image(systemName: app.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 11))
                        .frame(width: 18)
                        .foregroundStyle(app.muted ? .orange : .secondary)
                }
                .buttonStyle(.plain)

                ZStack(alignment: .leading) {
                    GeometryReader { geo in
                        Rectangle()
                            .fill(Color.secondary.opacity(0.35))
                            .frame(width: 1, height: 8)
                            .offset(x: geo.size.width * AppIdentity.unitySliderPosition, y: 4)
                    }
                    .frame(height: 16)
                    .allowsHitTesting(false)

                    Slider(
                        value: Binding(
                            get: { app.muted ? 0 : AppIdentity.sliderPosition(forVolume: app.volume) },
                            set: { pos in
                                var volume = AppIdentity.volume(forSliderPosition: pos)
                                if abs(volume - 1.0) < 0.04 { volume = 1.0 }
                                onVolumeChange(volume)
                            }
                        ),
                        in: 0...1
                    )
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct DisclosureSectionHeader: View {
    let title: String
    let subtitle: String?
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let subtitle, !isExpanded {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct DeviceRow: View {
    let name: String
    let icon: String
    let selected: Bool
    let badge: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .frame(width: 16)
                    .foregroundStyle(selected ? .primary : .secondary)
                Text(name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer()
                if let badge {
                    Text(badge)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                }
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .opacity(selected ? 1 : 0)
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(selected ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct WarningBanner: View {
    let message: String
    let buttonTitle: String?
    let action: (() -> Void)?
    var secondaryButtonTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .padding(.top, 1)
                Text(message)
                    .font(.system(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if secondaryButtonTitle == nil, let buttonTitle, let action {
                    Button(buttonTitle, action: action)
                        .controlSize(.small)
                }
            }
            if let secondaryButtonTitle, let secondaryAction {
                HStack(spacing: 8) {
                    Spacer()
                    Button(secondaryButtonTitle, action: secondaryAction)
                        .buttonStyle(.plain)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    if let buttonTitle, let action {
                        Button(buttonTitle, action: action)
                            .controlSize(.small)
                    }
                }
            }
        }
        .padding(8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}
