import XCTest

@testable import MoldableCore

/// Gzip, read: a member as `gzip` writes it (with and without the file's name in its
/// header), an answer that came compressed, and what is not gzip refused.
final class GzipTests: XCTestCase {
    /// 3,000 bytes of "the wiki, compressed: " over and over, gzipped with `gzip -n`.
    let plain = "H4sIAAAAAAAAAyvJSFUoz8zO1FFIzs8tKEotLk5NsVLgKhkVHhUeFR4VHhUeFR4VHhUeFR4VHhUePMIAAZuvR7gLAAA="
    /// The same, gzipped with the file's name in the header (FNAME).
    let named = "H4sICHLsFGsAA25hbWVkLnR4dAAryUhVKM/MztRRSM7PLShKLS5OTbFS4CoZFR4VHhUeFR4VHhUeFR4VHhUeFR4VHjzCAAGbr0e4CwAA"
    var expected: Data { Data(String(String(repeating: "the wiki, compressed: \n", count: 200).prefix(3000)).utf8) }

    func testAMemberIsInflated() throws {
        XCTAssertEqual(try Gzip.decompress(Data(base64Encoded: plain)!), expected)
        XCTAssertEqual(try Gzip.decompress(Data(base64Encoded: named)!), expected)
    }

    func testAnAnswerThatCameCompressedIsReadAsItWas() throws {
        var answer = Data("HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Type: application/json\r\n\r\n".utf8)
        answer.append(Data(base64Encoded: plain)!)
        let (status, headers, body) = try HTTP1.decode(answer)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(headers["content-encoding"], "gzip")
        XCTAssertEqual(body, expected)
    }

    func testWhatIsNotGzipIsRefused() {
        XCTAssertThrowsError(try Gzip.decompress(Data("not gzip at all, but long enough".utf8)))
        var short = Data(base64Encoded: plain)!
        short.removeLast(3)
        XCTAssertThrowsError(try Gzip.decompress(short))
    }
}
