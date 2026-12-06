import Foundation

/// Gzip (RFC 1952), read: what an answer over Iroh comes as when it was asked for
/// compressed (`Content-Encoding: gzip`). Foundation inflates raw DEFLATE
/// (`NSData.decompressed(using: .zlib)`); the gzip wrapper around it — a header, then
/// the CRC and the length — is read here.
public enum Gzip {
    public struct Malformed: Error, CustomStringConvertible {
        public var description: String
        public init(description: String) { self.description = description }
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var crc = UInt32(index)
        for _ in 0..<8 {
            crc = (crc & 1 != 0) ? (0xedb8_8320 ^ (crc >> 1)) : (crc >> 1)
        }
        return crc
    }

    /// IEEE 802.3 CRC-32 (RFC 1952 section 8.1.1.6.2).
    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8)
        }
        return crc ^ 0xffff_ffff
    }

    /// The data a gzip member holds.
    public static func decompress(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else {
            throw Malformed(description: "not gzip")
        }
        let flags = bytes[3]
        var at = 10
        func need(_ n: Int) throws {
            guard at + n <= bytes.count - 8 else { throw Malformed(description: "gzip's header runs past its end") }
        }
        if flags & 0x04 != 0 {  // FEXTRA: a length, then that many bytes
            try need(2)
            let length = Int(bytes[at]) | Int(bytes[at + 1]) << 8
            at += 2
            try need(length)
            at += length
        }
        for flag in [UInt8(0x08), 0x10] where flags & flag != 0 {  // FNAME, FCOMMENT: ended by a zero
            while true {
                try need(1)
                at += 1
                if bytes[at - 1] == 0 { break }
            }
        }
        if flags & 0x02 != 0 {  // FHCRC
            try need(2)
            at += 2
        }
        let deflated = Data(bytes[at..<(bytes.count - 8)])
        let inflated: Data
        do {
            inflated = try (deflated as NSData).decompressed(using: .zlib) as Data
        } catch {
            throw Malformed(description: "gzip's deflate stream is corrupt (\(error.localizedDescription))")
        }
        let n = bytes.count
        let crc = UInt32(bytes[n - 8]) | UInt32(bytes[n - 7]) << 8 | UInt32(bytes[n - 6]) << 16 | UInt32(bytes[n - 5]) << 24
        guard crc32(inflated) == crc else {
            throw Malformed(description: "gzip's CRC32 is not what it held")
        }
        let size = UInt32(bytes[n - 4]) | UInt32(bytes[n - 3]) << 8 | UInt32(bytes[n - 2]) << 16 | UInt32(bytes[n - 1]) << 24
        guard UInt32(truncatingIfNeeded: inflated.count) == size else {
            throw Malformed(description: "gzip's length is not what it held")
        }
        return inflated
    }
}
