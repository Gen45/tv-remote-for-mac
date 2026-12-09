import CryptoKit
import Foundation

enum TVKey: UInt64, Sendable {
    case home = 3
    case back = 4
    case up = 19
    case down = 20
    case left = 21
    case right = 22
    case select = 23
    case volumeUp = 24
    case volumeDown = 25
    case power = 26
    case playPause = 85
    case next = 87
    case previous = 88
    case mute = 164
    case settings = 176
}

enum TVRemoteEvent: Equatable, Sendable {
    case ready
    case power(Bool)
    case volume(level: Int, maximum: Int, muted: Bool)
}

enum TVProtocolError: LocalizedError, Equatable {
    case invalidCode
    case pairingRejected
    case unsupportedRemote
    case notReady
    case unexpectedMessage
    case malformedMessage
    case connectionClosed

    var errorDescription: String? {
        switch self {
        case .invalidCode:
            "Enter the six-character code shown on your TV."
        case .pairingRejected:
            "The TV rejected this pairing code. Request a new code and try again."
        case .unsupportedRemote:
            "The TV’s Remote Service does not support navigation commands."
        case .notReady:
            "The remote connection is still starting."
        case .unexpectedMessage:
            "The TV returned an unexpected response. Check that Android TV Remote Service is up to date."
        case .malformedMessage:
            "The TV returned an unreadable response."
        case .connectionClosed:
            "The TV closed the connection."
        }
    }
}

/// RSA integers from the certificates used for this connection, in unsigned big-endian order.
struct TVPairingKeys: Sendable {
    let clientModulus: Data
    let clientExponent: Data
    let serverModulus: Data
    let serverExponent: Data
}

protocol TVTransport: Sendable {
    func send(_ data: Data) async throws
    func receive() async throws -> Data
    func pairingKeys() async throws -> TVPairingKeys
}

/// Application protocol for one TLS connection. Pairing and remote control use separate sockets.
/// Field numbers follow tronikos/androidtvremote2's polo.proto and remotemessage.proto.
actor TVProtocolConnection {
    private enum Phase {
        case unused, negotiatingPairing, waitingForCode, confirmingCode
        case connectingRemote, remoteReady, closed
    }

    private enum PairingField: Int {
        case request = 10
        case requestAcknowledgment = 11
        case options = 20
        case configuration = 30
        case configurationAcknowledgment = 31
        case secret = 40
        case secretAcknowledgment = 41
    }

    private enum RemoteField: Int {
        case configure = 1
        case setActive = 2
        case error = 3
        case pingRequest = 8
        case pingResponse = 9
        case key = 10
        case start = 40
        case volume = 50
    }

    private struct RemoteFeatures: OptionSet, Sendable {
        let rawValue: UInt64

        static let ping = Self(rawValue: 1 << 0)
        static let keys = Self(rawValue: 1 << 1)
        static let power = Self(rawValue: 1 << 5)
        static let volume = Self(rawValue: 1 << 6)
        static let supported: Self = [.ping, .keys, .power, .volume]
    }

    private let transport: any TVTransport
    private var buffer = Data()
    private var phase: Phase = .unused

    init(transport: any TVTransport) {
        self.transport = transport
    }

    func beginPairing(clientName: String = "TV Remote for Mac") async throws {
        guard phase == .unused else { throw TVProtocolError.notReady }
        phase = .negotiatingPairing

        let inputRole: UInt64 = 1
        let hexadecimalEncoding = TVWire.integer(1, 3) + TVWire.integer(2, 6)
        let request = TVWire.string(1, "atvremote") + TVWire.string(2, clientName)
        let options = TVWire.message(1, hexadecimalEncoding) + TVWire.integer(3, inputRole)
        let configuration = TVWire.message(1, hexadecimalEncoding) + TVWire.integer(2, inputRole)

        defer {
            if phase == .negotiatingPairing { phase = .closed }
        }
        try await sendPairing(.request, request)
        try await expectPairing(.requestAcknowledgment)
        try await sendPairing(.options, options)
        try await expectPairing(.options)
        try await sendPairing(.configuration, configuration)
        try await expectPairing(.configurationAcknowledgment)
        phase = .waitingForCode
    }

    func finishPairing(code: String) async throws {
        guard phase == .waitingForCode else { throw TVProtocolError.notReady }
        let symbols = try Self.decodeCode(code)
        phase = .confirmingCode
        defer {
            if phase == .confirmingCode { phase = .closed }
        }

        let keys = try await transport.pairingKeys()
        var sha256 = SHA256()
        sha256.update(data: keys.clientModulus)
        sha256.update(data: keys.clientExponent)
        sha256.update(data: keys.serverModulus)
        sha256.update(data: keys.serverExponent)
        // The first byte checks the code against both TLS certificates. The last two bytes are the nonce.
        sha256.update(data: Data(symbols.dropFirst()))
        let secret = Data(sha256.finalize())
        guard secret.first == symbols.first else {
            phase = .waitingForCode
            throw TVProtocolError.invalidCode
        }

        try await sendPairing(.secret, TVWire.message(1, secret))
        try await expectPairing(.secretAcknowledgment)
        phase = .closed
    }

    func runRemote(onEvent: @escaping @Sendable (TVRemoteEvent) async -> Void) async throws {
        guard phase == .unused else { throw TVProtocolError.notReady }
        phase = .connectingRemote
        defer { phase = .closed }

        var features: RemoteFeatures = []
        while true {
            let packet = try await readPacket()
            if let configuration = try remoteMessage(.configure, in: packet) {
                let offered = RemoteFeatures(rawValue: configuration.integer(1) ?? 0)
                features = offered.intersection(.supported)
                guard features.contains(.keys) else { throw TVProtocolError.unsupportedRemote }
                let client = TVWire.integer(3, 1) + TVWire.string(4, "1")
                    + TVWire.string(5, "atvremote") + TVWire.string(6, "1.0.0")
                let response = TVWire.integer(1, features.rawValue) + TVWire.message(2, client)
                try await sendRemote(.configure, response)
            }
            if packet.message(RemoteField.setActive.rawValue) != nil {
                try await sendRemote(.setActive, TVWire.integer(1, features.rawValue))
            }
            if let ping = try remoteMessage(.pingRequest, in: packet) {
                let token = ping.integer(1) ?? 0
                let response = token == 0 ? Data() : TVWire.integer(1, token)
                try await sendRemote(.pingResponse, response)
            }
            if let start = try remoteMessage(.start, in: packet) {
                if phase == .connectingRemote {
                    phase = .remoteReady
                    await onEvent(.ready)
                }
                await onEvent(.power(start.integer(1) ?? 0 != 0))
            }
            if let volume = try remoteMessage(.volume, in: packet) {
                let maximum = Int(UInt32(truncatingIfNeeded: volume.integer(6) ?? 0))
                let level = Int(UInt32(truncatingIfNeeded: volume.integer(7) ?? 0))
                await onEvent(.volume(level: level, maximum: maximum, muted: volume.integer(8) ?? 0 != 0))
            }
            if phase == .connectingRemote, let error = try remoteMessage(.error, in: packet),
               error.integer(1) ?? 0 != 0 {
                throw TVProtocolError.unexpectedMessage
            }
        }
    }

    func send(_ key: TVKey) async throws {
        guard phase == .remoteReady else { throw TVProtocolError.notReady }
        let shortPress: UInt64 = 3
        try await sendRemote(.key, TVWire.integer(1, key.rawValue) + TVWire.integer(2, shortPress))
    }

    private func sendPairing(_ field: PairingField, _ body: Data) async throws {
        let envelope = TVWire.integer(1, 2) + TVWire.integer(2, 200)
        try await transport.send(TVWire.frame(envelope + TVWire.message(field.rawValue, body)))
    }

    private func expectPairing(_ field: PairingField) async throws {
        let packet = try await readPacket()
        if packet.integer(2) == 402 { throw TVProtocolError.pairingRejected }
        guard packet.integer(1) == 2, packet.integer(2) == 200, packet.message(field.rawValue) != nil else {
            throw TVProtocolError.unexpectedMessage
        }
    }

    private func sendRemote(_ field: RemoteField, _ body: Data) async throws {
        try await transport.send(TVWire.frame(TVWire.message(field.rawValue, body)))
    }

    private func remoteMessage(_ field: RemoteField, in packet: TVWireMessage) throws -> TVWireMessage? {
        try packet.message(field.rawValue).map(TVWireMessage.init)
    }

    private func readPacket() async throws -> TVWireMessage {
        while true {
            try Task.checkCancellation()
            if let body = try TVWire.nextFrame(in: &buffer) {
                return try TVWireMessage(body)
            }
            let chunk = try await transport.receive()
            guard !chunk.isEmpty else { throw TVProtocolError.connectionClosed }
            buffer.append(chunk)
        }
    }

    private static func decodeCode(_ code: String) throws -> [UInt8] {
        let symbols = Array(code.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard symbols.count == 6 else { throw TVProtocolError.invalidCode }
        let digits = try symbols.map { symbol -> UInt8 in
            switch symbol {
            case 48...57: symbol - 48
            case 65...70: symbol - 55
            case 97...102: symbol - 87
            default: throw TVProtocolError.invalidCode
            }
        }
        return [digits[0] << 4 | digits[1], digits[2] << 4 | digits[3], digits[4] << 4 | digits[5]]
    }
}
