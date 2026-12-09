import Foundation
import Security

struct TVIdentity: @unchecked Sendable {
    let reference: sec_identity_t
    let publicKey: RSAPublicKey

    private static let lock = NSLock()

    static func load() throws -> TVIdentity {
        let directory = URL.applicationSupportDirectory.appendingPathComponent("TV Remote", isDirectory: true)
        return try load(in: directory)
    }

    static func load(in directory: URL) throws -> TVIdentity {
        lock.lock()
        defer { lock.unlock() }

        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let file = directory.appendingPathComponent("pairing-identity.plist")
        let stored: StoredIdentity
        do {
            stored = try PropertyListDecoder().decode(StoredIdentity.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            stored = try StoredIdentity.generate()
            try PropertyListEncoder().encode(stored).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }

        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 2048
        ]
        guard let certificate = SecCertificateCreateWithData(nil, stored.certificate as CFData),
              let privateKey = SecKeyCreateWithData(stored.privateKey as CFData, attributes as CFDictionary, nil),
              let identity = SecIdentityCreate(nil, certificate, privateKey),
              let reference = sec_identity_create(identity),
              let publicKey = SecCertificateCopyKey(certificate) else {
            throw TVTLSError.identityUnavailable
        }
        return TVIdentity(reference: reference, publicKey: try RSAPublicKey(publicKey))
    }
}

struct RSAPublicKey: Sendable {
    let modulus: Data
    let exponent: Data

    init(_ key: SecKey) throws {
        guard let representation = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
            throw TVTLSError.identityUnavailable
        }
        var outer = DERReader(representation)
        var integers = DERReader(try outer.read(0x30))
        modulus = try integers.unsignedInteger()
        exponent = try integers.unsignedInteger()
    }
}

private struct StoredIdentity: Codable {
    let certificate: Data
    let privateKey: Data

    static func generate() throws -> StoredIdentity {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrIsPermanent as String: false
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil),
              let publicKey = SecKeyCopyPublicKey(key),
              let publicBytes = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
              let privateBytes = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
            throw TVTLSError.identityUnavailable
        }

        // The TV uses this self-signed certificate to authenticate its paired remote.
        let sha256WithRSA = DER.sequence(DER.oid([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 11]), DER.null)
        let rsa = DER.sequence(DER.oid([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 1]), DER.null)
        let name = DER.sequence(DER.tag(0x31, DER.sequence(
            DER.oid([0x55, 0x04, 0x03]),
            DER.tag(0x0c, Data("TV Remote for Mac".utf8))
        )))
        let now = Date()
        let start = now.addingTimeInterval(-24 * 60 * 60)
        let expiry = now.addingTimeInterval(10 * 365 * 24 * 60 * 60)
        let serial = Data([UInt8.random(in: 1...127)] + (0..<15).map { _ in UInt8.random(in: 0...255) })
        let body = DER.sequence(
            DER.tag(0xa0, DER.tag(0x02, Data([2]))),
            DER.tag(0x02, serial),
            sha256WithRSA,
            name,
            DER.sequence(DER.time(start), DER.time(expiry)),
            name,
            DER.sequence(rsa, DER.bitString(publicBytes))
        )
        guard let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, body as CFData, nil) else {
            throw TVTLSError.identityUnavailable
        }
        let certificate = DER.sequence(body, sha256WithRSA, DER.bitString(signature as Data))
        return StoredIdentity(certificate: certificate, privateKey: privateBytes)
    }
}

private enum DER {
    static let null = Data([0x05, 0])

    static func sequence(_ children: Data...) -> Data {
        tag(0x30, children.reduce(into: Data()) { $0.append($1) })
    }

    static func oid(_ bytes: [UInt8]) -> Data {
        tag(0x06, Data(bytes))
    }

    static func bitString(_ bytes: Data) -> Data {
        tag(0x03, Data([0]) + bytes)
    }

    static func time(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy"
        let generalized = formatter.string(from: date) >= "2050"
        formatter.dateFormat = generalized ? "yyyyMMddHHmmss'Z'" : "yyMMddHHmmss'Z'"
        return tag(generalized ? 0x18 : 0x17, Data(formatter.string(from: date).utf8))
    }

    static func tag(_ type: UInt8, _ value: Data) -> Data {
        if value.count < 128 {
            return Data([type, UInt8(value.count)]) + value
        }

        var count = value.count
        var length = [UInt8]()
        while count > 0 {
            length.insert(UInt8(count & 0xff), at: 0)
            count >>= 8
        }
        return Data([type, 0x80 | UInt8(length.count)] + length) + value
    }
}

private struct DERReader {
    let bytes: [UInt8]
    var offset = 0

    init(_ data: Data) {
        bytes = Array(data)
    }

    mutating func read(_ tag: UInt8) throws -> Data {
        guard try byte() == tag else { throw TVTLSError.unsupportedCertificate }
        var length = Int(try byte())
        if length & 0x80 != 0 {
            let lengthBytes = length & 0x7f
            guard (1...4).contains(lengthBytes) else { throw TVTLSError.unsupportedCertificate }
            length = 0
            for _ in 0..<lengthBytes {
                length = (length << 8) | Int(try byte())
            }
        }
        guard length <= bytes.count - offset else { throw TVTLSError.unsupportedCertificate }
        defer { offset += length }
        return Data(bytes[offset..<(offset + length)])
    }

    mutating func unsignedInteger() throws -> Data {
        let bytes = try read(0x02)
        guard let first = bytes.first, first & 0x80 == 0 else {
            throw TVTLSError.unsupportedCertificate
        }
        let unsigned = Data(bytes.drop(while: { $0 == 0 }))
        guard !unsigned.isEmpty else { throw TVTLSError.unsupportedCertificate }
        return unsigned
    }

    private mutating func byte() throws -> UInt8 {
        guard offset < bytes.count else { throw TVTLSError.unsupportedCertificate }
        defer { offset += 1 }
        return bytes[offset]
    }
}
