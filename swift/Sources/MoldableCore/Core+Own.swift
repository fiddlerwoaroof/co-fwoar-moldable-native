import Foundation

// What the session wrote itself (facts#fb0046ce): which writes a port holds, and whether
// what a rebuild brings is the session's own doing — the core's to say
// (interact/wrote, interact/rebuilt), the browser's too.
extension Core {
    /// A command of the session's own wrote while `key` was shown (a document's name and
    /// state) -> the writes the port holds after (`written` with it).
    public func wrote(written: JSON, key: JSON) throws -> JSON {
        try json("wrote", [written.serialized, key.serialized])
    }

    /// A rebuild has ended with `key` shown -> {"own": whether what it brings is the
    /// session's own doing, "written": what the port holds after}.
    public func rebuilt(written: JSON, key: JSON) throws -> JSON {
        try json("rebuilt", [written.serialized, key.serialized])
    }
}
