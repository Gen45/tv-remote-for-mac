import SwiftUI

@MainActor
struct RemoteView: View {
    @ObservedObject var model: RemoteModel
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focus: Focus?
    @State private var host = ""
    @State private var code = ""

    private enum Focus: Hashable { case host, code, remote }

    private var palette: RemotePalette { RemotePalette(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            Rectangle().fill(palette.line).frame(height: 1)

            switch model.phase {
            case .disconnected:
                ScrollView { setup.padding(22) }
                    .defaultScrollAnchor(.top)
            case .connecting, .awaitingCode:
                ScrollView { pairing.padding(22) }
            case .connected:
                remote
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
                    .focusable(interactions: .activate)
                    .focused($focus, equals: .remote)
                    .focusEffectDisabled()
                    .onKeyPress(phases: [.down, .repeat], action: handleKey)
            }
        }
        .frame(width: 388, height: 548)
        .background(palette.background)
        .foregroundStyle(palette.ink)
        .tint(palette.tint)
        .task { model.startDiscovery() }
        .onChange(of: model.phase, initial: true) { _, phase in
            switch phase {
            case .awaitingCode:
                code = ""
                focus = .code
            case .connected:
                code = ""
                focus = .remote
            case .disconnected, .connecting:
                focus = nil
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "tv")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(palette.tint)
                .frame(width: 44, height: 44)
                .background(palette.well, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("TV Remote")
                    .font(.system(size: 23, weight: .semibold))
                    .tracking(-0.5)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.phase == .connected ? palette.tint : palette.muted)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(status)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 12)

            if model.phase == .connected {
                key(.power, icon: "power", title: "Power", width: 40, height: 40, radius: 20)
            }
        }
    }

    private var status: String {
        switch model.phase {
        case .disconnected: "No TV connected"
        case .connecting: model.deviceName.map { "Connecting to \($0)…" } ?? "Connecting…"
        case .awaitingCode: model.deviceName.map { "Pairing with \($0)" } ?? "Pairing"
        case .connected:
            model.powerOn == false
                ? "\(model.deviceName ?? "TV") · Standby"
                : "\(model.deviceName ?? "TV") · Connected"
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 19) {
            VStack(alignment: .leading, spacing: 6) {
                heading("Connect a TV")
                hint("Connect your Mac and Android TV or Google TV to the same local network.")
            }

            if let error = model.errorMessage { errorLabel(error) }

            if let savedDevice = model.savedDeviceName {
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("Saved TV")
                    HStack(spacing: 9) {
                        Image(systemName: "tv")
                            .foregroundStyle(palette.tint)
                            .accessibilityHidden(true)
                        Text(savedDevice)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Button("Reconnect", action: model.reconnect)
                            .buttonStyle(RemoteButtonStyle(radius: 7, height: 28))
                        Menu {
                            Button("Forget Saved TV", role: .destructive, action: model.forgetDevice)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("Saved TV options")
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Nearby TVs")
                if model.discoveredTVs.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "network")
                            .foregroundStyle(palette.tint)
                            .accessibilityHidden(true)
                        hint(model.discoveryMessage ?? "Looking for TVs on your network…")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(palette.well, in: RoundedRectangle(cornerRadius: 12))
                } else {
                    ScrollView {
                        VStack(spacing: 5) {
                            ForEach(model.discoveredTVs) { tv in
                                Button { model.pair(with: tv) } label: {
                                    HStack(spacing: 9) {
                                        Image(systemName: "tv")
                                            .foregroundStyle(palette.tint)
                                        Text(tv.name)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(palette.muted)
                                    }
                                    .frame(height: 39)
                                    .padding(.horizontal, 11)
                                }
                                .buttonStyle(RemoteButtonStyle(radius: 9))
                                .accessibilityLabel("Connect to \(tv.name)")
                            }
                        }
                    }
                    .frame(height: min(CGFloat(model.discoveredTVs.count) * 44 - 5, 127))
                    if let message = model.discoveryMessage { hint(message) }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Connect manually")
                HStack(spacing: 8) {
                    TextField(
                        "TV IP address or hostname", text: $host,
                        prompt: Text("IP address or hostname").foregroundStyle(palette.muted)
                    )
                        .textFieldStyle(.plain)
                        .focused($focus, equals: .host)
                        .onSubmit(connectManual)
                        .modifier(RemoteFieldStyle(focused: focus == .host))
                    Button("Connect", action: connectManual)
                        .buttonStyle(RemoteButtonStyle(kind: .primary, radius: 8, height: 36))
                        .disabled(trimmedHost.isEmpty)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 17) {
            if model.phase == .awaitingCode {
                VStack(alignment: .leading, spacing: 6) {
                    heading("Enter the TV code")
                    hint("Enter the 6-character pairing code shown on your TV.")
                }
                TextField(
                    "TV pairing code", text: $code,
                    prompt: Text("6-character code").foregroundStyle(palette.muted)
                )
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .medium, design: .monospaced))
                    .focused($focus, equals: .code)
                    .onChange(of: code) { _, newValue in
                        let digits = newValue.uppercased().filter { "0123456789ABCDEF".contains($0) }
                        let filtered = String(digits.prefix(6))
                        if filtered != newValue { code = filtered }
                        model.clearError()
                    }
                    .onSubmit(submitCode)
                    .modifier(RemoteFieldStyle(focused: focus == .code))
                    .disabled(model.isSubmittingCode)
                if let error = model.errorMessage { errorLabel(error) }

                HStack(spacing: 8) {
                    Button("Pair", action: submitCode)
                        .buttonStyle(RemoteButtonStyle(kind: .primary, radius: 8, height: 36))
                        .disabled(code.count != 6 || model.isSubmittingCode)
                    Button("Cancel", action: model.disconnect)
                        .buttonStyle(RemoteButtonStyle(radius: 8, height: 36))
                    if model.isSubmittingCode {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Pairing")
                    }
                }
            } else {
                HStack(spacing: 11) {
                    ProgressView().controlSize(.small)
                    heading("Connecting…")
                }
                hint("Keep your TV on and connected to the network.")
                Button("Cancel", action: model.disconnect)
                    .buttonStyle(RemoteButtonStyle(radius: 8, height: 36))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var remote: some View {
        VStack(spacing: 12) {
            directionPad
                .padding(.bottom, 1)

            HStack(spacing: 7) {
                captionedKey(.back, icon: "arrow.uturn.backward", title: "Back")
                captionedKey(.home, icon: "house", title: "Home")
                captionedKey(.settings, icon: "gearshape", title: "Settings")
            }

            Rectangle().fill(palette.line).frame(height: 1)
                .padding(.top, 1)

            controlRow("Playback") {
                key(.previous, icon: "backward.end.fill", title: "Previous")
                key(.playPause, icon: "playpause.fill", title: "Play or pause")
                key(.next, icon: "forward.end.fill", title: "Next")
            }

            controlRow("Volume", detail: volumeDescription) {
                key(.volumeDown, icon: "minus", title: "Volume down")
                key(.mute, icon: model.volume?.muted == true ? "speaker.slash.fill" : "speaker.wave.1", title: "Toggle mute")
                key(.volumeUp, icon: "plus", title: "Volume up")
            }

            Spacer(minLength: 0)

            HStack(spacing: 7) {
                Image(systemName: "keyboard")
                    .accessibilityHidden(true)
                Text("Arrows · Return · Esc · Space")
                    .accessibilityLabel("Keyboard shortcuts")
                    .accessibilityHint(keyboardHelp)
                    .help(keyboardHelp)
                Spacer(minLength: 8)
                Button("Disconnect", action: model.disconnect)
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.tint)
                    .help("Disconnect from this TV")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(palette.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var directionPad: some View {
        ZStack {
            Circle()
                .fill(palette.well)
                .overlay { Circle().strokeBorder(palette.line, lineWidth: 1) }
                .accessibilityHidden(true)

            key(.up, icon: "chevron.up", title: "Up", width: 56, height: 44, radius: 22, kind: .direction)
                .offset(y: -73)
            key(.left, icon: "chevron.left", title: "Left", width: 44, height: 56, radius: 22, kind: .direction)
                .offset(x: -73)
            Button { model.send(.select) } label: {
                Text("OK")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 70, height: 70)
            }
            .buttonStyle(RemoteButtonStyle(kind: .primary, radius: 35))
            .accessibilityLabel("Select")
            .help("Select (Return)")
            key(.right, icon: "chevron.right", title: "Right", width: 44, height: 56, radius: 22, kind: .direction)
                .offset(x: 73)
            key(.down, icon: "chevron.down", title: "Down", width: 56, height: 44, radius: 22, kind: .direction)
                .offset(y: 73)
        }
        .frame(width: 218, height: 218)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Direction pad")
    }

    private func controlRow<Controls: View>(
        _ name: String,
        detail: String? = nil,
        @ViewBuilder controls: () -> Controls
    ) -> some View {
        HStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 2) {
                sectionTitle(name)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.muted)
                }
            }
            Spacer(minLength: 0)
            controls()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }

    private var volumeDescription: String? {
        guard let volume = model.volume else { return nil }
        if volume.muted { return "Muted" }
        return "\(volume.level) / \(volume.maximum)"
    }

    private let keyboardHelp = "Arrow keys navigate, Return selects, Escape goes back, and Space plays or pauses."

    private func captionedKey(_ command: TVKey, icon: String, title: String) -> some View {
        Button { model.send(command) } label: {
            Label(title, systemImage: icon)
                .labelStyle(.titleAndIcon)
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(RemoteButtonStyle(radius: 9))
    }

    private func key(
        _ command: TVKey,
        icon: String,
        title: String,
        width: CGFloat = 58,
        height: CGFloat = 39,
        radius: CGFloat = 9,
        kind: RemoteButtonStyle.Kind = .key
    ) -> some View {
        Button { model.send(command) } label: {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: width, height: height)
        }
        .buttonStyle(RemoteButtonStyle(kind: kind, radius: radius))
        .accessibilityLabel(title)
        .help(title)
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 21, weight: .semibold))
            .tracking(-0.35)
            .accessibilityAddTraits(.isHeader)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(palette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func errorLabel(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(palette.error)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func connectManual() {
        if !trimmedHost.isEmpty { model.pair(host: trimmedHost) }
    }

    private func submitCode() {
        if code.count == 6 && !model.isSubmittingCode { model.submit(code: code) }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard model.phase == .connected,
              press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }

        let command: TVKey
        switch press.key {
        case .upArrow: command = .up
        case .downArrow: command = .down
        case .leftArrow: command = .left
        case .rightArrow: command = .right
        case .return where press.phase == .down: command = .select
        case .escape where press.phase == .down: command = .back
        case .space where press.phase == .down: command = .playPause
        default: return .ignored
        }
        model.send(command)
        return .handled
    }
}

private struct RemoteButtonStyle: ButtonStyle {
    enum Kind { case key, primary, direction }

    var kind: Kind = .key
    let radius: CGFloat
    var height: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        RemoteButtonSurface(configuration: configuration, kind: kind, radius: radius, height: height)
    }
}

private struct RemoteButtonSurface: View {
    let configuration: ButtonStyle.Configuration
    let kind: RemoteButtonStyle.Kind
    let radius: CGFloat
    let height: CGFloat?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        let palette = RemotePalette(colorScheme)
        let interactive = isEnabled && (configuration.isPressed || hovered)
        let shape = RoundedRectangle(cornerRadius: radius)

        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, height == nil ? 0 : 13)
            .frame(height: height)
            .foregroundStyle(kind == .primary ? palette.onAccent : palette.ink)
            .background {
                switch kind {
                case .key:
                    shape.fill(interactive ? palette.hover : palette.key)
                        .overlay { shape.strokeBorder(palette.line, lineWidth: 1) }
                case .primary:
                    shape.fill(palette.accent)
                        .overlay { shape.fill(.black.opacity(configuration.isPressed ? 0.14 : interactive ? 0.06 : 0)) }
                case .direction:
                    shape.fill(interactive ? palette.hover : .clear)
                }
            }
            .opacity(isEnabled ? 1 : 0.48)
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

private struct RemoteFieldStyle: ViewModifier {
    let focused: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = RemotePalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: 8)
        content
            .padding(.horizontal, 11)
            .frame(height: 36)
            .background(palette.key, in: shape)
            .overlay { shape.strokeBorder(focused ? palette.tint : palette.line, lineWidth: focused ? 2 : 1) }
    }
}

private struct RemotePalette {
    private let dark: Bool

    init(_ scheme: ColorScheme) { dark = scheme == .dark }

    var background: Color { color(0xEFF4F1, 0x172224) }
    var well: Color { color(0xDFEAE5, 0x233337) }
    var key: Color { color(0xF9FCFA, 0x202E31) }
    var hover: Color { color(0xD5E7DE, 0x32484B) }
    var line: Color { color(0xC5D5CE, 0x43595B) }
    var ink: Color { color(0x203731, 0xEDF6F3) }
    var muted: Color { color(0x4E655E, 0xB4C8C5) }
    var tint: Color { color(0x2F665A, 0xB8EBDE) }
    var accent: Color { color(0xBDE4D6, 0xB9EFE2) }
    var onAccent: Color { color(0x213C34, 0x17362E) }
    var error: Color { color(0x913622, 0xFFB49F) }

    private func color(_ light: UInt32, _ darkValue: UInt32) -> Color {
        let value = dark ? darkValue : light
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}
