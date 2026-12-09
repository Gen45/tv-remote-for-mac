import Combine
import dnssd
import Foundation
import Network

@MainActor
final class RemoteModel: ObservableObject {
    enum Phase: Equatable {
        case disconnected, connecting, awaitingCode, connected
    }

    struct Volume: Equatable {
        let level: Int
        let maximum: Int
        let muted: Bool
    }

    private struct SavedDevice: Codable {
        let name: String
        let host: String
        let remotePort: UInt16
        let serviceID: String?
        let fingerprint: Data
    }

    private struct Pairing {
        let name: String
        let host: String
        let remotePort: UInt16
        let serviceID: String?
        let identity: TVIdentity
        let transport: TVTLSConnection
        let session: TVProtocolConnection
    }

    @Published private(set) var phase: Phase = .disconnected
    @Published private(set) var discoveredTVs: [DiscoveredTV] = []
    @Published private(set) var deviceName: String?
    @Published private(set) var savedDeviceName: String?
    @Published private(set) var discoveryMessage: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var volume: Volume?
    @Published private(set) var powerOn: Bool?
    @Published private(set) var isSubmittingCode = false

    private static let savedDeviceKey = "pairedTV.v1"
    private static let pairingPort: NWEndpoint.Port = 6467
    private static let remotePort: UInt16 = 6466

    private let defaults: UserDefaults
    private var savedDevice: SavedDevice?
    private var browser: NWBrowser?
    private var operationID = UUID()
    private var connectionTask: Task<Void, Never>?
    private var transport: TVTLSConnection?
    private var session: TVProtocolConnection?
    private var pairing: Pairing?
    private var commandTask: Task<Void, Never>?
    private var commands: [TVKey] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.savedDeviceKey),
           let device = try? PropertyListDecoder().decode(SavedDevice.self, from: data),
           device.fingerprint.count == 32, device.remotePort > 0 {
            savedDevice = device
            savedDeviceName = device.name
        }
    }

    func startDiscovery() {
        guard browser == nil else { return }
        discoveryMessage = nil
        let nextBrowser = NWBrowser(for: .bonjour(type: "_androidtvremote2._tcp", domain: "local."), using: .tcp)
        browser = nextBrowser
        nextBrowser.browseResultsChangedHandler = { [weak self, weak nextBrowser] results, _ in
            MainActor.assumeIsolated {
                guard let self, let nextBrowser, self.browser === nextBrowser else { return }
                let devices = Set(results.compactMap { result -> DiscoveredTV? in
                    guard case let .service(name, type, domain, _) = result.endpoint else { return nil }
                    return DiscoveredTV(name: name, type: type, domain: domain)
                })
                self.discoveredTVs = devices.sorted { first, second in
                    let comparison = first.name.localizedStandardCompare(second.name)
                    return comparison == .orderedSame ? first.id < second.id : comparison == .orderedAscending
                }
            }
        }
        nextBrowser.stateUpdateHandler = { [weak self, weak nextBrowser] state in
            MainActor.assumeIsolated {
                guard let self, let nextBrowser, self.browser === nextBrowser else { return }
                switch state {
                case .ready:
                    self.discoveryMessage = nil
                case .waiting(let error):
                    self.discoveryMessage = Self.discoveryErrorMessage(error)
                    self.discoveredTVs = []
                case .failed(let error):
                    self.discoveryMessage = Self.discoveryErrorMessage(error)
                    self.discoveredTVs = []
                    self.browser = nil
                    nextBrowser.cancel()
                default:
                    break
                }
            }
        }
        nextBrowser.start(queue: .main)
    }

    func pair(with tv: DiscoveredTV) {
        if let savedDevice, savedDevice.serviceID == tv.id {
            connect(to: savedDevice, endpoint: tv.endpoint)
            return
        }
        let id = startOperation(name: tv.name)
        connectionTask = Task { [weak self] in
            do {
                let target = try await ServiceResolver().resolve(tv)
                try Task.checkCancellation()
                try await self?.beginPairing(
                    name: tv.name, host: target.host, remotePort: target.remotePort, serviceID: tv.id, id: id
                )
            } catch {
                self?.fail(error, for: id)
            }
        }
    }

    func pair(host: String) {
        guard let host = Self.normalizedHost(host) else {
            errorMessage = "Enter the TV’s IP address or hostname."
            return
        }
        if let savedDevice, Self.sameHost(savedDevice.host, host) {
            reconnect()
            return
        }
        let id = startOperation(name: host)
        connectionTask = Task { [weak self] in
            do {
                try await self?.beginPairing(name: host, host: host, remotePort: Self.remotePort, serviceID: nil, id: id)
            } catch {
                self?.fail(error, for: id)
            }
        }
    }

    func submit(code: String) {
        guard phase == .awaitingCode, let pairing, !isSubmittingCode else { return }
        isSubmittingCode = true
        errorMessage = nil
        let id = operationID
        connectionTask = Task { [weak self] in
            do {
                try await pairing.session.finishPairing(code: code)
                let fingerprint = try await pairing.transport.peerFingerprint()
                guard let self, self.operationID == id else { return }
                let device = SavedDevice(name: pairing.name, host: pairing.host, remotePort: pairing.remotePort,
                                         serviceID: pairing.serviceID, fingerprint: fingerprint)
                let data = try PropertyListEncoder().encode(device)
                self.defaults.set(data, forKey: Self.savedDeviceKey)
                self.savedDevice = device
                self.savedDeviceName = device.name
                self.connect(to: device, identity: pairing.identity)
            } catch TVProtocolError.invalidCode {
                guard let self, self.operationID == id else { return }
                self.isSubmittingCode = false
                self.errorMessage = "That code didn’t match. Enter the six characters shown on your TV."
            } catch {
                self?.fail(error, for: id)
            }
        }
    }

    func reconnect() {
        guard let savedDevice else { return }
        connect(to: savedDevice)
    }

    func disconnect() {
        resetConnection()
        errorMessage = nil
    }

    func forgetDevice() {
        disconnect()
        defaults.removeObject(forKey: Self.savedDeviceKey)
        savedDevice = nil
        savedDeviceName = nil
    }

    func clearError() {
        errorMessage = nil
    }

    func send(_ key: TVKey) {
        guard phase == .connected, let session, commands.count < 64 else { return }
        commands.append(key)
        guard commandTask == nil else { return }
        let id = operationID
        commandTask = Task { [weak self] in
            do {
                while let next = self?.nextCommand(for: id) {
                    try await session.send(next)
                }
                if let self, self.operationID == id { self.commandTask = nil }
            } catch {
                self?.fail(error, for: id)
            }
        }
    }

    private func beginPairing(name: String, host: String, remotePort: UInt16, serviceID: String?, id: UUID) async throws {
        guard operationID == id else { return }
        let identity = try TVIdentity.load()
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: Self.pairingPort)
        let transport = TVTLSConnection(endpoint: endpoint, identity: identity, expectedFingerprint: nil)
        let session = TVProtocolConnection(transport: transport)
        self.transport = transport
        try await transport.open()
        try await session.beginPairing()
        guard operationID == id else { return }
        pairing = Pairing(name: name, host: host, remotePort: remotePort, serviceID: serviceID,
                          identity: identity, transport: transport, session: session)
        phase = .awaitingCode
    }

    private func connect(to device: SavedDevice, endpoint: NWEndpoint? = nil, identity: TVIdentity? = nil) {
        let id = startOperation(name: device.name)
        do {
            let identity = try identity ?? TVIdentity.load()
            let discovered = discoveredTVs.first { $0.id == device.serviceID }
            let port = NWEndpoint.Port(rawValue: device.remotePort) ?? 6466
            let endpoint = endpoint ?? discovered?.endpoint ?? .hostPort(host: NWEndpoint.Host(device.host), port: port)
            let transport = TVTLSConnection(endpoint: endpoint, identity: identity, expectedFingerprint: device.fingerprint)
            let session = TVProtocolConnection(transport: transport)
            self.transport = transport
            self.session = session
            connectionTask = Task { [weak self] in
                do {
                    try await transport.open()
                    try await session.runRemote { [weak self] event in
                        await self?.receive(event, for: id)
                    }
                    self?.fail(TVProtocolError.connectionClosed, for: id)
                } catch {
                    self?.fail(error, for: id)
                }
            }
        } catch {
            fail(error, for: id)
        }
    }

    private func receive(_ event: TVRemoteEvent, for id: UUID) {
        guard operationID == id else { return }
        switch event {
        case .ready:
            phase = .connected
        case .power(let on):
            powerOn = on
        case .volume(let level, let maximum, let muted):
            volume = Volume(level: level, maximum: maximum, muted: muted)
        }
    }

    private func nextCommand(for id: UUID) -> TVKey? {
        guard operationID == id, !commands.isEmpty else { return nil }
        return commands.removeFirst()
    }

    private func startOperation(name: String) -> UUID {
        resetConnection()
        errorMessage = nil
        deviceName = name
        phase = .connecting
        return operationID
    }

    private func resetConnection() {
        operationID = UUID()
        connectionTask?.cancel()
        connectionTask = nil
        commandTask?.cancel()
        commandTask = nil
        commands.removeAll()
        transport?.close()
        transport = nil
        session = nil
        pairing = nil
        isSubmittingCode = false
        volume = nil
        powerOn = nil
        deviceName = nil
        phase = .disconnected
    }

    private func fail(_ error: Error, for id: UUID) {
        guard operationID == id else { return }
        let wasPairing = phase == .awaitingCode
        resetConnection()
        if wasPairing, error is TVProtocolError {
            errorMessage = "Pairing ended. Select the TV again to request a new code."
        } else {
            errorMessage = error.localizedDescription
        }
    }

    private static func discoveryErrorMessage(_ error: NWError) -> String {
        if case .dns(let code) = error, code == kDNSServiceErr_PolicyDenied {
            return "Allow TV Remote in System Settings › Privacy & Security › Local Network."
        }
        return "TV discovery is unavailable. Check your network or enter the TV’s IP address."
    }

    private static func normalizedHost(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = text.hasPrefix("[") && text.hasSuffix("]") ? String(text.dropFirst().dropLast()) : text
        if IPv4Address(host) != nil || IPv6Address(host) != nil { return host }
        let hostname = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard hostname.utf8.count <= 253 else { return nil }
        let labels = hostname.split(separator: ".", omittingEmptySubsequences: false)
        let valid = !labels.isEmpty && labels.allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
                label.utf8.allSatisfy { byte in
                    (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
                }
        }
        return valid ? host : nil
    }

    private static func sameHost(_ first: String, _ second: String) -> Bool {
        first.trimmingCharacters(in: CharacterSet(charactersIn: ".")).caseInsensitiveCompare(
            second.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        ) == .orderedSame
    }
}
