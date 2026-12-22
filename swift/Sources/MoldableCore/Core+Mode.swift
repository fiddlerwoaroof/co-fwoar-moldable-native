import Foundation

// MARK: - A tool's mode, and the designer, which is one

extension Core {
    /// The command table in force while a tool is shown (`co.fwoar.moldable-native.loop/in-mode`):
    /// the tool's commands ("commands" of its `mode`) over the rest.
    public func inMode(table: JSON, mode: JSON) throws -> JSON { try json("inMode", [table.serialized, mode.serialized]) }

    /// The tested answers in force then: whether a tool's own command applies is the tool's
    /// to say ("holds").
    public func modeTested(_ tested: JSON, mode: JSON) throws -> JSON {
        try json("modeTested", [tested.serialized, mode.serialized])
    }

    /// `run` while a tool is shown: a command of its own runs on the state of its mode, and
    /// the answer says so ("mode": true); any other as it would.
    public func run(table: JSON, command: JSON, given: JSON = [:], state: JSON, tested: JSON = [:], mode: JSON) throws -> JSON {
        try json(
            "runInMode",
            [written(table), command.serialized, given.serialized, state.serialized, tested.serialized, mode.serialized])
    }

    /// What is to be read to open the designer at its address
    /// (`co.fwoar.moldable-native.designer/opening`), or nil where it designs nothing.
    func designerOpening(_ address: String) throws -> JSON? {
        let opening = try json("designerOpening", [address])
        return opening.isNull ? nil : opening
    }

    /// The designer begun on what was read -> as `designerStep` answers.
    func designerOpened(_ opening: JSON, _ answers: JSON) throws -> JSON {
        try json("designerOpened", [opening.serialized, answers.serialized])
    }

    /// A command of the designer's run, its frame's state as the loop left it (nil: as it
    /// was) -> {"shown" "effects" ["canvas"]} (`co.fwoar.moldable-native.designer`).
    func designerStep(_ command: JSON, frame: JSON?) throws -> JSON {
        try json("designerStep", [command.serialized, frame.map { $0.serialized as Any } ?? NSNull()])
    }
}
