import Foundation
import Observation

/// The designer, over a server: a UI document or a view opened by its address, its working
/// copy, and what each of the designer's commands does to it. All of that is the core's
/// (`co.fwoar.moldable-native.designer`, over the browser designer's own
/// `co.fwoar.moldable.working-copy`); this asks the server what the core says to ask, gives
/// it the answers, and holds what it says to draw (`shown`) and the copy drawn (`session`).
///
/// It is a tool in a mode (`Session.Mode`) of a session of its own, so what it shows is in
/// another window than the session it was opened from: its commands are run by that one
/// command loop — a gadget's, the toolbar's, a menu's — each in its turn, the next over what
/// the last came to, the server's answer included.
@MainActor
@Observable
public final class Designer {
    /// Shows the working copy drawn, as a picture: its own commands are not in force.
    public let session: Session
    /// The designer's address (`MoldedView.address`).
    public let address: String
    /// What a port draws (`co.fwoar.moldable-native.designer/shown`): "title" "subtitle"
    /// "status" "amiss", the panes "outline" "palette" "properties" "problems", "right",
    /// "selected". Empty until it is open.
    public private(set) var shown: JSON = [:]
    /// Why it could not be opened.
    public private(set) var failure: String?
    /// Whether the server draws no copy for a port (it is older than that): its own designer,
    /// the web's, is to be shown in this one's place.
    public private(set) var isElsewhere = false
    /// How many times the copy has been drawn.
    public private(set) var drawings = 0
    @ObservationIgnored private var giving: [String: String] = [:]
    /// Whether something is held, dragged.
    @ObservationIgnored private var holding = false

    /// A designer at `address`, beside the session it was asked for in.
    public init(_ address: String, beside opener: Session) {
        self.address = address
        session = Session(beside: opener)
    }

    public var isOpen: Bool { shown["mode"] != nil }
    public var title: String { shown["title"]?.string ?? "" }
    public var subtitle: String { shown["subtitle"]?.string ?? "" }
    /// What is amiss with the copy as it stands, to be said.
    public var complaint: String? { shown["amiss"]?.bool == true ? shown["status"]?.string : session.notice }
    public var problems: [JSON] { shown["problems"]?["problems"]?.array ?? [] }
    /// The path of the node selected, as a pane says its own ("path"); nil where none is.
    public var selected: JSON? { shown["selected"].flatMap { $0.isNull ? nil : $0 } }
    public var properties: JSON? { shown["properties"].flatMap { $0.isNull ? nil : $0 } }
    /// How many times it has been saved.
    public var saves: Int { shown["saves"]?.number.map { Int($0) } ?? 0 }
    public var showsProperties: Bool { shown["right"]?.bool ?? true }
    /// The pane the properties' side shows ("node", "sources", "state", "edn"), and the
    /// gadget that chooses another.
    public var pane: String { shown["pane"]?.string ?? "node" }
    public var tabs: JSON { shown["tabs"]?["gadget"] ?? [:] }
    /// The panes of the document's sources, its state and interaction, and its text
    /// (`co.fwoar.moldable.designing`).
    public var sources: JSON { shown["sources"] ?? [:] }
    public var state: JSON { shown["state"] ?? [:] }
    public var text: JSON { shown["edn"] ?? [:] }

    /// Whether it holds changes that are not saved: made, or typed and not yet given.
    public var isEdited: Bool { shown["edited"]?.bool == true || !typed.isEmpty }

    /// Whether a command of the designer's may be run now — with what was typed given first,
    /// so a value typed can be saved.
    public func enabled(_ name: String) -> Bool {
        session.enabled(name) || (name == "designer-save" && isOpen && !typed.isEmpty)
    }

    /// The live names of the properties whose value is typed and not yet given.
    private var typed: [String] {
        Self.edits(in: shown).compactMap { $0["edits"]?.string }.filter { session.uncommitted(live: $0) }
    }

    /// What each gadget of the sources, state and text panes that holds what is typed under
    /// a live name was drawn with, by that name.
    private static func drawnLive(in shown: JSON) -> [String: JSON] {
        var out: [String: JSON] = [:]
        func walk(_ json: JSON) {
            if let object = json.object {
                if let live = object["live"]?.string, object["class"] != nil { out[live] = object["value"] ?? .null }
                for value in object.values { walk(value) }
            } else if let array = json.array {
                for value in array { walk(value) }
            }
        }
        for pane in ["sources", "state", "edn"] { walk(shown[pane] ?? .null) }
        return out
    }

    /// The panes the selected node's properties are edited in.
    private static func edits(in shown: JSON) -> [JSON] {
        ["fields", "common"].flatMap { shown["properties"]?[$0]?.array ?? [] }.compactMap { $0["pane"] }
    }
}

// MARK: - What is done

extension Designer {
    /// Read what is designed and draw it.
    public func open() async {
        failure = nil
        do {
            let address = address
            guard let opening = try await session.room.ask({ try $0.designerOpening(address) }) else {
                failure = "There is nothing to design at \(address)."
                return
            }
            var answers: [String: JSON] = [:]
            for (what, path) in opening["reads"]?.object ?? [:] {
                do {
                    answers[what] = try await session.transport.read(path.text, [])
                } catch let refused as HTTPTransport.Refused where refused.status == 404 && what == "saved" {
                    // (there is none saved: a new one)
                } catch {
                    // (where the server will not say which models may be asked, nothing is asked)
                    guard what == "models" else { throw error }
                }
            }
            let read = JSON.object(answers)
            try await session.inTurn {
                await take(try await session.room.ask { try $0.designerOpened(opening, read) })
            }
        } catch {
            failure = plainly(error)
        }
    }

    /// Run one of the designer's commands, [name arg …]: what is typed in its properties is
    /// given first, so it is of the node it was typed for, and is saved with the rest.
    public func run(_ command: JSON) async {
        await giveTyped()
        await session.run(command)
    }

    /// Something taken hold of: what a row of the outline or a component of the palette says
    /// it holds ("drag"). While it is held the outline says where it can be let go
    /// (`drops`), each place with the command letting go there runs.
    public func drag(_ what: JSON) async {
        holding = true
        await session.inTurn { await step(["drag", what]) }
    }

    /// What was held let go of, wherever that was.
    public func dragEnded() async {
        guard holding else { return }
        holding = false
        await session.inTurn { await step(["drag-end"]) }
    }

    /// What was held let go of at a place of the outline's: its command run (the browser's
    /// designer's, `design-edit`), which Undo takes back as any edit.
    public func drop(_ command: JSON) async {
        await dragEnded()
        await run(command)
    }

    /// The places what is held can be let go in the outline, each {"parent" "index"
    /// "command"}; none while nothing is held.
    public var drops: [JSON] { shown["outline"]?["gadget"]?["drops"]?.array ?? [] }

    /// Save the copy -> whether nothing is left unsaved.
    public func save() async -> Bool {
        await run(["designer-save"])
        return !isEdited
    }

    /// A value typed under a live name is given to its property's command (once, though both
    /// Return and leaving the field say so).
    public func give(_ live: String) async {
        guard let held = session.held(live), giving[live] != held else { return }
        giving[live] = held
        await session.commit(live: live)
        giving[live] = nil
    }

    private func giveTyped() async {
        await session.written()
        for live in typed { await give(live) }
    }

    /// What a command of the designer's left, done: the state its frame is in, then its
    /// effects, each given to the core.
    private func did(_ out: JSON) async {
        let effects = out["effects"]?.array ?? []
        await step(effects.first ?? [], frame: out["state"])
        for effect in effects.dropFirst() { await step(effect) }
    }

    private func step(_ command: JSON, frame: JSON? = nil) async {
        do {
            await take(try await session.room.ask { try $0.designerStep(command, frame: frame) })
        } catch {
            session.say(plainly(error))
        }
    }

    /// What the core says is now shown, shown — with what can be done in it, at once — and
    /// what it leaves done.
    private func take(_ out: JSON) async {
        let next = out["shown"] ?? shown
        let mode = Session.Mode(json: next["mode"] ?? [:], panes: Self.edits(in: next)) { [weak self] in
            await self?.did($0)
        }
        let canvas = out["canvas"].map { DisplayedScreen.custom(.init(tree: PaneTree($0))) }
        await session.once {
            $0.mode = mode
            if let canvas { $0.displayed = canvas }
        } _: {
            session.mode = mode
            if let canvas {
                session.displayed = canvas
                drawings += 1
            }
            // (what was typed for another node is not this one's, and what was typed in a pane
            // of what is now drawn otherwise — another source, the text changed — is not)
            let before = Self.drawnLive(in: shown)
            let now = Self.drawnLive(in: next)
            let selection = next["selected"] != shown["selected"]
            session.release { ($0.hasPrefix("property") && selection) || (before[$0] != nil && before[$0] != now[$0]) }
            shown = next
        }
        for effect in out["effects"]?.array ?? [] { await perform(effect) }
    }

    private func perform(_ effect: JSON) async {
        let parts = effect.array ?? []
        switch parts.first?.string {
        case "post":
            guard let path = parts[at: 1]?.string, let body = parts[at: 2], let reply = parts[at: 3]?.array else { return }
            let said: JSON
            do {
                said = ["answer": try await session.transport.write(path, body)]
            } catch {
                said = ["failed": .string(plainly(error))]
            }
            await step(.array(reply + [said]))
        case "elsewhere":
            isElsewhere = true
        default:
            break  // (closing it, and asking about what is not saved, is the window's)
        }
    }
}
