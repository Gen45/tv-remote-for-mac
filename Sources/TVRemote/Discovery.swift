import dnssd
import Foundation
import Network

struct DiscoveredTV: Identifiable, Hashable, Sendable {
    let name: String
    let type: String
    let domain: String

    var id: String { "\(name)\u{1F}\(type)\u{1F}\(domain)" }

    var endpoint: NWEndpoint {
        .service(name: name, type: type, domain: domain, interface: nil)
    }
}

@MainActor
final class ServiceResolver {
    struct Target {
        let host: String
        let remotePort: UInt16
    }

    enum ResolveError: LocalizedError {
        case missingAddress
        case network(DNSServiceErrorType)

        var errorDescription: String? {
            switch self {
            case .network(let code) where code == kDNSServiceErr_PolicyDenied:
                "Allow TV Remote in System Settings › Privacy & Security › Local Network."
            case .missingAddress, .network:
                "The TV’s network address couldn’t be found. Try the TV again or enter its IP address."
            }
        }
    }

    private var reference: DNSServiceRef?
    private var continuation: CheckedContinuation<Target, Error>?
    private var timeout: Task<Void, Never>?

    func resolve(_ device: DiscoveredTV) async throws -> Target {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                start(device)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func start(_ device: DiscoveredTV) {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = DNSServiceResolve(&reference, 0, 0, device.name, device.type, device.domain, {
            _, _, _, status, _, host, port, _, _, context in
            guard let context else { return }
            // DNSServiceSetDispatchQueue below schedules this callback on the main queue.
            MainActor.assumeIsolated {
                let resolver = Unmanaged<ServiceResolver>.fromOpaque(context).takeUnretainedValue()
                if status != kDNSServiceErr_NoError {
                    resolver.finish(.failure(ResolveError.network(status)))
                } else if let host, port != 0 {
                    let target = Target(host: String(cString: host), remotePort: UInt16(bigEndian: port))
                    resolver.finish(.success(target))
                } else {
                    resolver.finish(.failure(ResolveError.missingAddress))
                }
            }
        }, context)

        guard status == kDNSServiceErr_NoError, let reference else {
            finish(.failure(ResolveError.network(status)))
            return
        }
        let queueStatus = DNSServiceSetDispatchQueue(reference, .main)
        guard queueStatus == kDNSServiceErr_NoError else {
            finish(.failure(ResolveError.network(queueStatus)))
            return
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) }
            catch { return }
            self?.finish(.failure(ResolveError.missingAddress))
        }
    }

    private func finish(_ result: Result<Target, Error>) {
        timeout?.cancel()
        timeout = nil
        if let reference {
            DNSServiceRefDeallocate(reference)
            self.reference = nil
        }
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }
}
