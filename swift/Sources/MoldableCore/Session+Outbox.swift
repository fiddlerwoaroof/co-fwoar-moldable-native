import Foundation

// MARK: - The session's writes, through the outbox of its server's copy (Outbox)

extension Session {
    var carrier: Outbox.Carrier { Outbox.Carrier(room: room, transport: transport) }

    /// Whether what is shown was drawn on the device, from the copy.
    var drawnFromCopy: Bool {
        guard case .document(let shown) = displayed else { return false }
        return shown.graph != nil
    }

    /// What waits to be sent, or was not taken, said in a line, and the command that shows it:
    /// {"text" "command" "label"}, for a port to draw as it draws `changed`.
    public var outboxNote: JSON? { outbox.note }

    /// An effect that writes, handed to the outbox -> whether a tree was drawn; nil for an
    /// effect that is none (the core's to say). It is done once it is kept: nothing waits on
    /// the server, and what the server says of it is said when it comes.
    func write(_ effect: JSON) async -> Bool? {
        let accepted = accepted
        guard let asked = try? await room.ask({ try $0.outboxEffect(effect) }), !asked.isNull else { return nil }
        guard var step = asked["step"]?.object else {
            refuse(asked["lacks"]?.string ?? "not done", accepted)
            return false
        }
        step["id"] = .string(UUID().uuidString)
        notice = nil
        let out = await outbox.step(.object(step), by: carrier, for: self)
        // (declined, or not kept: it was said, and the view that asked keeps what was typed)
        guard let out, out["did"]?.string != "refused" else {
            if let accepted { refusals.insert(accepted.id) }
            return false
        }
        return true
    }

    /// The copy brought to the server's behind what is shown, where one is kept.
    func bringAlong() async {
        guard hasGraph, let cache else { return }
        switch try? await caughtUp(cache) {
        case .changed?: await renew()
        case .absent?: await sync(quietly: true)
        default: break
        }
    }
}

extension PaneTree {
    /// Whether it is the device's to draw and to answer for, the server there or not: the UI
    /// of the outbox, of which a server holds nothing (known by the behaviour it asks for).
    var isTheDevices: Bool { behaviour("outbox") != nil }
}
