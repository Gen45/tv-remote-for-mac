import Foundation

// Android TV uses length-delimited Protocol Buffers over a TLS byte stream.
enum TVWire {
    private static let maximumFrameSize = 1_048_576

    static func frame(_ body: Data) -> Data {
        varint(UInt64(body.count)) + body
    }

    static func nextFrame(in buffer: inout Data) throws -> Data? {
        var index = buffer.startIndex
        guard let size = try readVarint(from: buffer, index: &index, limit: 5) else {
            return nil
        }
        guard size <= maximumFrameSize else {
            throw TVProtocolError.malformedMessage
        }
        guard Int(size) <= buffer.endIndex - index else {
            return nil
        }
        let end = index + Int(size)
        let frame = Data(buffer[index..<end])
        buffer.removeFirst(end - buffer.startIndex)
        return frame
    }

    static func integer(_ field: Int, _ value: UInt64) -> Data {
        varint(UInt64(field << 3)) + varint(value)
    }

    static func message(_ field: Int, _ value: Data) -> Data {
        varint(UInt64(field << 3 | 2)) + varint(UInt64(value.count)) + value
    }

    static func string(_ field: Int, _ value: String) -> Data {
        message(field, Data(value.utf8))
    }

    private static func varint(_ value: UInt64) -> Data {
        var data = Data()
        var remaining = value
        while remaining >= 128 {
            data.append(UInt8(truncatingIfNeeded: remaining) | 128)
            remaining >>= 7
        }
        data.append(UInt8(remaining))
        return data
    }

    fileprivate static func readVarint(from data: Data, index: inout Int, limit: Int = 10) throws -> UInt64? {
        var value: UInt64 = 0
        for byteIndex in 0..<limit {
            guard index < data.endIndex else {
                return nil
            }
            let byte = data[index]
            index += 1
            guard byteIndex != 9 || byte <= 1 else {
                throw TVProtocolError.malformedMessage
            }
            value |= UInt64(byte & 127) << (byteIndex * 7)
            if byte < 128 {
                return value
            }
        }
        throw TVProtocolError.malformedMessage
    }
}

/// Decodes the integer and length-delimited fields consumed by Remote v2.
/// Unknown fixed-width fields can be skipped without knowing their schema.
struct TVWireMessage {
    private var integers: [Int: UInt64] = [:]
    private var messages: [Int: Data] = [:]

    init(_ data: Data) throws {
        var index = data.startIndex
        while index < data.endIndex {
            let tag = try Self.readInteger(from: data, index: &index)
            guard tag >> 3 > 0, tag <= UInt32.max else {
                throw TVProtocolError.malformedMessage
            }
            let field = Int(tag >> 3)
            switch tag & 7 {
            case 0:
                integers[field] = try Self.readInteger(from: data, index: &index)
            case 1:
                index = try Self.end(after: 8, in: data, index: index)
            case 2:
                let size = try Self.readInteger(from: data, index: &index)
                let end = try Self.end(after: size, in: data, index: index)
                messages[field] = data[index..<end]
                index = end
            case 5:
                index = try Self.end(after: 4, in: data, index: index)
            default:
                throw TVProtocolError.malformedMessage
            }
        }
    }

    func integer(_ field: Int) -> UInt64? {
        integers[field]
    }

    func message(_ field: Int) -> Data? {
        messages[field]
    }

    private static func readInteger(from data: Data, index: inout Int) throws -> UInt64 {
        guard let value = try TVWire.readVarint(from: data, index: &index) else {
            throw TVProtocolError.malformedMessage
        }
        return value
    }

    private static func end(after size: UInt64, in data: Data, index: Int) throws -> Int {
        guard size <= UInt64(data.endIndex - index) else {
            throw TVProtocolError.malformedMessage
        }
        return index + Int(size)
    }
}
