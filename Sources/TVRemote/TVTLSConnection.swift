import CryptoKit
import Foundation
import Network
import Security

enum TVTLSError: LocalizedError {
    case identityUnavailable
    case unsupportedCertificate
    case televisionChanged
    case timedOut
    case disconnected

    var errorDescription: String? {
        switch self {
        case .identityUnavailable:
            return "The Mac’s pairing identity could not be loaded."
        case .unsupportedCertificate:
            return "The TV returned an unsupported certificate."
        case .televisionChanged:
            return "The TV’s certificate changed. Forget the saved TV, then pair it again."
        case .timedOut:
            return "The TV didn’t respond. Check that it’s awake and on the same network."
        case .disconnected:
            return "The TV closed the connection."
        }
    }
}

final class TVTLSConnection: TVTransport, @unchecked Sendable {
    private struct Peer {
        let certificate: SecCertificate

        var fingerprint: Data {
            Data(SHA256.hash(data: SecCertificateCopyData(certificate) as Data))
        }
    }

    // Network callbacks and all mutable state run on this queue.
    private let queue = DispatchQueue(label: "TV Remote TLS")
    private let identity: TVIdentity
    private let expectedFingerprint: Data?
    private var connection: NWConnection!
    private var peer: Peer?
    private var verificationError: TVTLSError?
    private var openWaiter: CheckedContinuation<Void, Error>?
    private var openDeadline: DispatchWorkItem?
    private var readDeadline: DispatchWorkItem?
    private var failure: Error?

    init(endpoint: NWEndpoint, identity: TVIdentity, expectedFingerprint: Data?) {
        self.identity = identity
        self.expectedFingerprint = expectedFingerprint
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_local_identity(options, identity.reference)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_verify_block(options, { [weak self] _, trust, complete in
            guard let self else {
                complete(false)
                return
            }
            let reference = sec_trust_copy_ref(trust).takeRetainedValue()
            let chain = SecTrustCopyCertificateChain(reference) as? [SecCertificate]
            guard let certificate = chain?.first else {
                self.verificationError = .unsupportedCertificate
                complete(false)
                return
            }
            let peer = Peer(certificate: certificate)
            if let expectedFingerprint = self.expectedFingerprint, peer.fingerprint != expectedFingerprint {
                self.verificationError = .televisionChanged
                complete(false)
                return
            }
            // Pairing authenticates the first connection using the TV's on-screen code.
            self.peer = peer
            complete(true)
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        connection = NWConnection(to: endpoint, using: NWParameters(tls: tls, tcp: tcp))
    }

    func open() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async { [self] in
                    if let failure = self.failure {
                        continuation.resume(throwing: failure)
                        return
                    }
                    self.openWaiter = continuation
                    let timeout = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.terminate(self.verificationError ?? TVTLSError.timedOut)
                    }
                    self.openDeadline = timeout
                    self.queue.asyncAfter(deadline: .now() + 12, execute: timeout)
                    self.connection.stateUpdateHandler = { [weak self] state in
                        self?.stateChanged(state)
                    }
                    self.connection.start(queue: self.queue)
                }
            }
        } onCancel: {
            self.close()
        }
    }

    func close() {
        queue.async {
            self.terminate(CancellationError())
        }
    }

    func peerFingerprint() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard let peer = self.peer else {
                    continuation.resume(throwing: TVTLSError.unsupportedCertificate)
                    return
                }
                continuation.resume(returning: peer.fingerprint)
            }
        }
    }

    func pairingKeys() async throws -> TVPairingKeys {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    guard let certificate = self.peer?.certificate,
                          let key = SecCertificateCopyKey(certificate) else {
                        throw TVTLSError.unsupportedCertificate
                    }
                    let server = try RSAPublicKey(key)
                    continuation.resume(returning: TVPairingKeys(
                        clientModulus: self.identity.publicKey.modulus,
                        clientExponent: self.identity.publicKey.exponent,
                        serverModulus: server.modulus,
                        serverExponent: server.exponent
                    ))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func send(_ data: Data) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async {
                    if let failure = self.failure {
                        continuation.resume(throwing: failure)
                        return
                    }
                    self.connection.send(content: data, completion: .contentProcessed { error in
                        if let error = self.failure ?? error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume()
                        }
                    })
                }
            }
        } onCancel: {
            self.close()
        }
    }

    func receive() async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    if let failure = self.failure {
                        continuation.resume(throwing: failure)
                        return
                    }
                    let timeout = DispatchWorkItem { [weak self] in
                        self?.terminate(TVTLSError.timedOut)
                    }
                    self.readDeadline = timeout
                    self.queue.asyncAfter(deadline: .now() + 35, execute: timeout)
                    self.connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, error in
                        self.readDeadline?.cancel()
                        self.readDeadline = nil
                        if let failure = self.failure {
                            continuation.resume(throwing: failure)
                        } else if let data, !data.isEmpty {
                            continuation.resume(returning: data)
                        } else {
                            continuation.resume(throwing: error ?? TVTLSError.disconnected)
                        }
                    }
                }
            }
        } onCancel: {
            self.close()
        }
    }

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            openDeadline?.cancel()
            openWaiter?.resume()
            openWaiter = nil
        case .failed(let error):
            terminate(verificationError ?? error)
        case .waiting where verificationError != nil:
            if let verificationError { terminate(verificationError) }
        case .cancelled:
            terminate(TVTLSError.disconnected)
        default:
            break
        }
    }

    private func terminate(_ error: Error) {
        guard failure == nil else { return }
        failure = error
        openDeadline?.cancel()
        readDeadline?.cancel()
        openWaiter?.resume(throwing: error)
        openWaiter = nil
        connection.cancel()
    }
}
