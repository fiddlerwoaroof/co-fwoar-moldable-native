import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

extension PortTests {
    /// What a click on an object does is the table in force where it is: in the
    /// inspector, select drills into it (another column); in another document it opens
    /// it. A port asks this of a link in a run of text as of any presentation, never
    /// following its address first (ticket c26f6b83).
    func testAClickInTheInspectorDrillsWhereElsewhereItOpens() async throws {
        let s = try await session()
        let grace: JSON = ["eid": 4, "type": "person", "title": "Grace Hopper", "object": "grace", "ns": "person"]
        await s.show("inspect")
        let inInspector = await s.hit("select", on: grace)
        XCTAssertEqual(inInspector?["command"], ["drill", "object"])
        await s.show("browse")
        let elsewhere = await s.hit("select", on: grace)
        XCTAssertNotEqual(elsewhere?["command"]?[0]?.string, "drill")
    }
}
