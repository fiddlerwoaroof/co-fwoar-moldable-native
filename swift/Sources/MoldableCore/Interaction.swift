import Foundation

/// What a port draws by that only the core can say, worked out before it is drawn and
/// published with what it is about (`Session.can`): the command table in force, the
/// commands that may not be run now, the toolbar's rows, what is being shown, and of each
/// presentation what a gesture on it runs. No view asks the core: it reads this.
///
/// Every presentation's menu is in it, and not only what a click would do: whether there
/// is a menu decides how a presentation is drawn (one with neither is not sensitive), a menu
/// asked for as it is raised would open empty, and all of it together is one call into the
/// core (`Core.answers`), with the table read once.
public struct Interaction: Sendable {
    /// What is said of one presentation.
    public struct Answer: Sendable, Equatable {
        /// What a click (a tap) runs, and a describe: {"command" "doc" ["result"]}, or nil.
        public var select: JSON?
        public var describe: JSON?
        /// The menu it raises: one entry per command a translator offers.
        public var menu: [JSON] = []
        /// The line said while it is pointed at; nil where nothing applies.
        public var line: String?
        /// Whether something might be dropped on it.
        public var drops = false

        static let nothing = Answer()

        /// What a gesture runs, where it is one of those worked out.
        public func hit(_ gesture: String) -> JSON? { gesture == "select" ? select : gesture == "describe" ? describe : nil }
    }

    /// Something the application's core offers (`Core.offered`), asked for a drawing.
    struct Offer: Hashable, Sendable {
        let name: String
        let args: [String]
    }

    /// What is asked about: the presentations of some trees, the commands their gadgets
    /// are written with, what the application's core is to say of them.
    struct Asked: Sendable, Equatable {
        var presentations: Set<JSON> = []
        var commands: Set<JSON> = []
        var offers: Set<Offer> = []

        func union(_ other: Asked) -> Asked {
            Asked(
                presentations: presentations.union(other.presentations), commands: commands.union(other.commands),
                offers: offers.union(other.offers))
        }
    }

    /// What it is worked out from.
    struct Basis: Sendable, Equatable {
        /// The shown view's command table, and its frame's.
        var table: JSON?
        var frameTable: JSON?
        /// The answers held of the tested translators and commands, and what the slots hold.
        var tested: JSON = [:]
        var state: JSON = [:]
        /// The type of the object wanted, while one is pointed at.
        var accepting: String?
        /// The mode of the tool shown, if one is (`Session.Mode`).
        var mode: JSON?
        var words: JSON = [:]
        /// The frame's document and the address shown, for what is being shown.
        var frame: String?
        var address: String?
        /// What is drawn: the panes whose presentations and gadgets are asked about.
        var roots: [JSON] = []
        /// Counts the times what the application's core answers from has changed
        /// (`Session.askOffersAgain`): what it said before is asked again.
        var told = 0
        /// What something drawn asked about that is in none of them.
        var wished = Asked()
    }

    var basis = Basis()
    /// What the roots hold to be asked about.
    var found = Asked()
    var table: JSON?
    /// The tested answers in force: the basis's, and a tool's for its own commands.
    var tested: JSON = [:]
    var disabled: Set<String> = []
    /// What a press of a key with no modifier runs, by the key (`Core.bareKeys`).
    var keys: [String: String] = [:]
    /// What each command the toolbar presents as "choices" offers (`Core.choices`).
    var choices: [String: Choices] = [:]
    var withheld: [String: String] = [:]
    var toolbar: [[JSON]]?
    var current: [[JSON]] = []
    var answers: [JSON: Answer] = [:]
    var commands: [JSON: Bool] = [:]
    /// What the application's core answered: its text, nil for none, or what went wrong.
    var offers: [Offer: Result<String?, Core.Failure>] = [:]
    /// What could not be worked out, to be said.
    var problem: String?
}

/// What an application's core is to be asked about a pane tree before it is drawn (a root
/// pane and the state it is in -> offers by name, each with its arguments).
public typealias Foresight = @Sendable (_ root: JSON, _ state: JSON) -> [(name: String, args: [String])]

extension Interaction.Asked {
    /// What some panes hold to be asked about.
    static func inside(_ roots: [JSON], state: JSON, foresight: Foresight?) -> Interaction.Asked {
        var out = Interaction.Asked()
        func walk(_ x: JSON) {
            switch x {
            case .object(let o):
                if x.isPresentation { out.presentations.insert(x) }
                if o["class"] != nil, let command = x.gadgetCommand { out.commands.insert(command) }
                for (key, value) in o where key != "table" { walk(value) }
            case .array(let a): a.forEach(walk)
            default: break
            }
        }
        for root in roots {
            walk(root)
            for (name, args) in foresight?(root, state) ?? [] { out.offers.insert(.init(name: name, args: args)) }
        }
        return out
    }
}

public extension JSON {
    /// Of a gadget's spec, the command it issues as it writes it ([name, arg …]): its
    /// activation, else its new value's, else its files'.
    var gadgetCommand: JSON? {
        ["activate", "value-changed", "file"].lazy.compactMap { self[$0] }.first { $0.array?.first?.string != nil }
    }
}

extension CoreRoom {
    /// How many presentations are asked about between others' calls: a tap waits for no
    /// more than this.
    static let batch = 48

    /// What can be done where `basis` says, taking from `last` what is still so.
    nonisolated func interaction(
        _ basis: Interaction.Basis, over last: Interaction, foresight: Foresight?
    ) async throws -> Interaction {
        var out = last
        out.basis = basis
        out.problem = nil
        let was = last.basis
        let sameTable = basis.table == was.table && basis.frameTable == was.frameTable && basis.mode == was.mode
        let sameTested = sameTable && basis.tested == was.tested
        let sameState = sameTested && basis.state == was.state
        if !sameState || basis.frame != was.frame || basis.address != was.address {
            let before = out
            out = try await ask { core in
                var out = before
                if !sameTable { core.inherit(into: &out) }
                core.tested(into: &out)
                core.disabled(into: &out)
                out.keys = out.table.flatMap { try? core.bareKeys(table: $0, tested: out.tested, state: basis.state) } ?? [:]
                out.choices = out.table.flatMap { try? core.choices(table: $0, state: basis.state) } ?? [:]
                // why each disabled one is, what would enable it (facts#1c19c138)
                out.withheld =
                    out.table.flatMap { try? core.withheld(table: $0, tested: out.tested, state: basis.state) } ?? [:]
                if !sameTable {
                    out.toolbar = out.table.flatMap { try? core.toolbar(table: $0) }
                }
                core.current(into: &out)
                return out
            }
        }
        if basis.roots != was.roots || (foresight != nil && basis.state != was.state) {
            out.found = .inside(basis.roots, state: basis.state, foresight: foresight)
        }
        let asked = out.found.union(basis.wished)
        // (what was said of a presentation holds while these do; of a command, the state too)
        let sameWords = sameTested && basis.accepting == was.accepting && basis.words == was.words
        out.answers = sameWords ? last.answers.filter { asked.presentations.contains($0.key) } : [:]
        out.commands = sameState ? last.commands.filter { asked.commands.contains($0.key) } : [:]
        out.offers = basis.told == was.told ? last.offers.filter { asked.offers.contains($0.key) } : [:]
        let presentations = asked.presentations.filter { out.answers[$0] == nil }
        try await answer(Array(presentations), asked.commands.filter { out.commands[$0] == nil }, into: &out)
        try await offer(asked.offers.filter { out.offers[$0] == nil }, into: &out)
        return out
    }

    private nonisolated func answer(_ presentations: [JSON], _ commands: Set<JSON>, into out: inout Interaction) async throws {
        guard let table = out.table else { return }
        var basis = out.basis
        basis.tested = out.tested
        let asking = basis
        var commands = Array(commands)
        var rest = presentations[...]
        while !rest.isEmpty || !commands.isEmpty {
            let some = Array(rest.prefix(CoreRoom.batch))
            let asked = commands
            // (a core that cannot say leaves nothing sensitive: said, never passed over)
            let answered = try await ask { core in Result { try core.answers(of: some, and: asked, table: table, basis: asking) } }
            if case .failure(let error) = answered, out.problem == nil { out.problem = plainly(error) }
            let said = try? answered.get()
            for (i, p) in some.enumerated() { out.answers[p] = said.flatMap { $0.presentations[at: i] } ?? .nothing }
            for (i, c) in asked.enumerated() { out.commands[c] = said.flatMap { $0.commands[at: i] } ?? true }
            commands = []
            rest = rest.dropFirst(CoreRoom.batch)
        }
    }

    private nonisolated func offer(_ offers: Set<Interaction.Offer>, into out: inout Interaction) async throws {
        var rest = Array(offers)[...]
        while !rest.isEmpty {
            let some = Array(rest.prefix(CoreRoom.batch))
            let said = try await ask { core in some.map { offer in Result { try core.offered(offer.name, offer.args) } } }
            for (offer, answer) in zip(some, said) {
                out.offers[offer] = answer.mapError { $0 as? Core.Failure ?? Core.Failure(description: plainly($0)) }
            }
            rest = rest.dropFirst(CoreRoom.batch)
        }
    }
}

extension Array {
    subscript(at i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

extension Core {
    /// The command table in force: the shown view's over its frame's.
    fileprivate func inherit(into out: inout Interaction) {
        let basis = out.basis
        guard basis.table != nil || basis.frameTable != nil else {
            out.table = nil
            return
        }
        do {
            out.table = try inherit(parent: basis.frameTable, child: basis.table)
            if let mode = basis.mode, let table = out.table { out.table = try inMode(table: table, mode: mode) }
        } catch {
            // never the view's table alone: an empty one would hide the frame's router
            out.problem = plainly(error)
            out.table = basis.frameTable ?? basis.table
        }
    }

    fileprivate func tested(into out: inout Interaction) {
        let basis = out.basis
        out.tested = basis.mode.flatMap { try? modeTested(basis.tested, mode: $0) } ?? basis.tested
    }

    fileprivate func disabled(into out: inout Interaction) {
        let basis = out.basis
        out.disabled = out.table.flatMap { try? disabled(table: $0, tested: out.tested, state: basis.state) } ?? []
    }

    /// What is being shown: of the address shown and the frame's route table. None before
    /// anything is shown, or where there is no frame to route by.
    fileprivate func current(into out: inout Interaction) {
        out.current = []
        guard let address = out.basis.address, let frame = out.basis.frame, let table = out.table,
            let path = (try? parseAddress(address))?["path"]?.string
        else { return }
        out.current = (try? current(table: table, frame: frame, path: path)) ?? []
    }

    /// What a port draws presentations by, and whether commands as they are written may be
    /// run now: each in its order.
    func answers(
        of presentations: [JSON], and commands: [JSON], table: JSON, basis: Interaction.Basis
    ) throws -> (presentations: [Interaction.Answer], commands: [Bool]) {
        let said: JSON = try answers(table: table, basis: basis, presentations: presentations, commands: commands)
        let answers = (said["presentations"]?.array ?? []).map { a in
            Interaction.Answer(
                select: a["select"], describe: a["describe"], menu: a["menu"]?.array ?? [], line: a["line"]?.string,
                drops: a["drops"]?.bool ?? false)
        }
        return (answers, (said["commands"]?.array ?? []).map { $0.bool ?? true })
    }
}
