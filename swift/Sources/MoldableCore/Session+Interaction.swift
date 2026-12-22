import Foundation
import Observation

/// What can be done where the session is, as it was last worked out (`Interaction`): each
/// part observed on its own, so what reads one is drawn again when that one changes.
@MainActor
@Observable
public final class Can {
    public fileprivate(set) var table: JSON?
    public fileprivate(set) var disabled: Set<String> = []
    public fileprivate(set) var withheld: [String: String] = [:]
    public fileprivate(set) var keys: [String: String] = [:]
    public fileprivate(set) var choices: [String: Choices] = [:]
    public fileprivate(set) var toolbar: [[JSON]]?
    public fileprivate(set) var current: [[JSON]] = []
    fileprivate(set) var answers: [JSON: Interaction.Answer] = [:]
    fileprivate(set) var commands: [JSON: Bool] = [:]
    fileprivate(set) var offers: [Interaction.Offer: Result<String?, Core.Failure>] = [:]
    /// The whole it is the parts of.
    @ObservationIgnored fileprivate(set) var made = Interaction()

    fileprivate func take(_ next: Interaction) {
        made = next
        if table != next.table { table = next.table }
        if disabled != next.disabled { disabled = next.disabled }
        if withheld != next.withheld { withheld = next.withheld }
        if keys != next.keys { keys = next.keys }
        if choices != next.choices { choices = next.choices }
        if toolbar != next.toolbar { toolbar = next.toolbar }
        if current != next.current { current = next.current }
        if answers != next.answers { answers = next.answers }
        if commands != next.commands { commands = next.commands }
        offers = next.offers
    }
}

/// What the session shows that what can be done depends on: changed as one (`Session.once`).
struct Surroundings {
    var displayed: DisplayedScreen
    /// Whether `displayed` is another screen than the one shown: what was wished for there,
    /// and the panes shown beside it, go with it.
    var arriving = false
    var frame: String?
    var frameTree: PaneTree?
    var wanted: Wanted?
    var mode: Session.Mode?
    var address: String?
    /// The panes drawn apart from the tree shown: a sheet's, a card's, a view asked for.
    var beside: [JSON]
    var asking: PaneTree?
    var described: PaneTree?
}

extension Session {
    /// How many trees drawn apart are kept in mind (`Surroundings.beside`).
    private static let besides = 16

    private var surroundings: Surroundings {
        Surroundings(
            displayed: displayed, frame: frame, frameTree: frameTree, wanted: wanted, mode: mode, address: address, beside: beside,
            asking: asking?.tree, described: described?.tree)
    }

    private func basis(of s: Surroundings) -> Interaction.Basis {
        Interaction.Basis(
            table: s.displayed.tree?.table, frameTable: s.frameTree?.table, tested: s.displayed.applying, state: s.displayed.state,
            accepting: s.wanted.flatMap { $0.isValue ? nil : $0.type }, mode: s.mode?.json, words: gestureWords, frame: s.frame,
            address: s.address,
            roots: ([s.displayed.tree, s.frameTree, s.asking, s.described].map { $0?.root } + (s.mode?.panes ?? [])
                + (s.arriving ? [] : s.beside)).compactMap {
                    $0
                },
            told: told, wished: s.arriving ? .init() : wished)
    }

    /// Make a change to what is shown, in one turn with what can be done once it is made —
    /// worked out first, on the core's thread, while what was shown stays and can be used
    /// -> false, and nothing made, where it was overtaken meanwhile.
    @discardableResult
    func once(
        while current: @autoclosure () -> Bool = true, _ change: (inout Surroundings) -> Void, _ make: () -> Void
    ) async -> Bool {
        // (where something else it depends on changed meanwhile it is worked out again; a few
        // times at most, the rest being settled after)
        for _ in 0..<3 {
            var next = surroundings
            change(&next)
            let basis = basis(of: next)
            let worked = basis == can.made.basis ? can.made : try? await room.interaction(basis, over: can.made, foresight: foresight)
            if !current() { return false }
            var now = surroundings
            change(&now)
            guard self.basis(of: now) == basis else { continue }
            if let worked { take(worked) }
            if next.arriving { (wished, beside) = (.init(), []) }
            make()
            settle()
            return true
        }
        if !current() { return false }
        make()
        settle()
        return true
    }

    /// The same for a change to the document shown: made to it as it is then (where the
    /// reader has scrolled to meanwhile is kept).
    func document(while current: @autoclosure () -> Bool, _ change: (inout Displayed.Document) -> Void) async {
        func changed(_ displayed: DisplayedScreen) -> DisplayedScreen {
            guard case .document(var d) = displayed else { return displayed }
            change(&d)
            return .document(d)
        }
        await once(while: current()) {
            $0.displayed = changed($0.displayed)
        } _: {
            displayed = changed(displayed)
        }
    }

    private func take(_ worked: Interaction) {
        can.take(worked)
        if let problem = worked.problem { notice = problem }
    }

    /// Have what can be done worked out again where what it depends on has changed: what
    /// is drawn by stays as it was until it is.
    func settle() {
        guard settling == nil else { return }
        settling = Task { [weak self] in
            while let self {
                let basis = self.basis(of: self.surroundings)
                if basis == self.can.made.basis { break }
                guard let worked = try? await self.room.interaction(basis, over: self.can.made, foresight: self.foresight) else { break }
                if self.basis(of: self.surroundings) == basis { self.take(worked) }
            }
            self?.settling = nil
        }
    }

    /// When what is drawn by is what is so now.
    public func settled() async {
        await Task.yield()  // (what was wished for in this turn)
        settle()
        while let settling { await settling.value }
    }

    /// Panes about to be drawn apart from the tree shown (a card, a sheet, a view asked for):
    /// what can be done with what is in them is worked out first.
    public func ready(_ root: JSON?) async {
        guard let root, !beside.contains(root) else { return }
        func adding(_ beside: [JSON]) -> [JSON] { Array((beside + [root]).suffix(Session.besides)) }
        await once {
            $0.beside = adding($0.beside)
        } _: {
            beside = adding(beside)
        }
    }

    /// Something drawn asks about what was not foreseen: it is asked, and drawn again by
    /// the answer.
    private func wish(_ change: (inout Interaction.Asked) -> Void) {
        let before = wished
        change(&wished)
        guard wished != before, !wishing else { return }
        wishing = true
        // (not now: what asks is being drawn)
        Task { [weak self] in
            self?.wishing = false
            self?.settle()
        }
    }
}

// What a view reads as it is drawn.
extension Session {
    /// What can be done where the session is: the shown view's command table over its
    /// frame's (CLIM's inheritance, `co.fwoar.moldable-native.loop/inherit`) — a view
    /// the application makes itself, with no table, still has the frame's (its router's
    /// commands, by which every address is followed). Nil before anything is shown.
    public var commandTable: JSON? { can.table }

    /// The commands of the table that may not be run now, by name: one that needs an
    /// operation this session's capability lacks (the table's "ops"), or whose `:when`
    /// does not hold in the state shown (`tested`'s "commands"). It is the core's to
    /// say (`co.fwoar.moldable-native.loop/disabled`); a port draws what names one —
    /// a gadget, a menu's entry, a toolbar's item — disabled, or not at all.
    public var disabledCommands: Set<String> { can.disabled }

    /// What a gesture on a presentation runs, its menu and its line, in the input context.
    public func answer(for presentation: JSON) -> Interaction.Answer {
        if let answer = can.answers[presentation] { return answer }
        if can.table != nil { wish { $0.presentations.insert(presentation) } }
        return .nothing
    }

    /// The same, as it is now: whatever has changed since it was last worked out is waited for.
    public func answered(for presentation: JSON) async -> Interaction.Answer {
        await settled()
        if can.answers[presentation] == nil {
            _ = answer(for: presentation)
            await settled()
        }
        return can.answers[presentation] ?? .nothing
    }

    /// The command table of what is shown: the one drawn by, waited for only where the trees
    /// it is of were set since.
    func tableInForce() async -> JSON? {
        let basis = can.made.basis
        if basis.table != displayed.tree?.table || basis.frameTable != frameTree?.table || basis.mode != mode?.json { await settled() }
        return commandTable
    }

    /// Why the command called `name` may not be run, where that is for want of an operation
    /// this connection was not given: the core's words, for a control that stays though it is
    /// disabled (a menu's entry). Nil for one that may be, or that only does not apply now.
    public func withheld(_ name: String) -> String? { can.withheld[name] }

    /// The command a press of `key` with no modifier runs now, while nothing is typed
    /// into, by name — a character, or a key the framework names ("Home", "End",
    /// "PageUp", "PageDown") — or nil where it runs none and the press is the platform's.
    /// The core's to say (`co.fwoar.moldable-native.loop/bare-keys`), worked out with the
    /// table in force: a port's key monitor names the key and reads this.
    public func command(forKey key: String) -> String? { can.keys[key] }

    /// Press a key with no modifier, while nothing is typed into -> whether it ran a
    /// command (`command(forKey:)`): a key that runs none is left to the platform.
    @discardableResult
    public func press(_ key: String) -> Bool {
        guard let name = command(forKey: key) else { return false }
        Task { await run([.string(name)]) }
        return true
    }

    /// What the command called `name` offers where the toolbar presents it as "choices"
    /// (`Core.choices`): the values its argument may take and the one it stands at, or nil
    /// where it offers none — it is then a button, and asks in its sheet.
    public func choices(_ name: String) -> Choices? { can.choices[name] }

    /// Run the command called `name` with `value` as its one argument: what choosing one of
    /// its `choices` does.
    public func choose(_ name: String, _ value: String) {
        Task { await run([.string(name), .string(value)]) }
    }

    /// Whether the command called `name` may be run now (`disabledCommands`).
    public func enabled(_ name: String) -> Bool { !can.disabled.contains(name) }

    /// Whether a command as it is written ([name, arg …]) may be run now: with its
    /// arguments, so a `:when` about the object it is given is answered for that object;
    /// one the name alone holds back is not asked again.
    public func enabled(command: JSON) -> Bool {
        guard let name = command.array?.first?.string else { return true }
        guard enabled(name) else { return false }
        if let said = can.commands[command] { return said }
        if can.table != nil { wish { $0.commands.insert(command) } }
        return true
    }

    /// What the application's core answered, for a drawing (a formula as MathML): asked
    /// before the tree was drawn where the application foresaw it (`foresight`), else now,
    /// and what reads this is drawn again by the answer. -> nil until then, and for none.
    public func said(_ name: String, _ args: [String]) -> String? { (try? answered(name, args)?.get()) ?? nil }

    /// The same, with what went wrong; nil while it is being asked.
    public func answered(_ name: String, _ args: [String]) -> Result<String?, Core.Failure>? {
        let offer = Interaction.Offer(name: name, args: args)
        if let said = can.offers[offer] { return said }
        wish { $0.offers.insert(offer) }
        return nil
    }

    /// What the application's core said may no longer be so (what it answers from changed):
    /// it is drawn by until it has been asked again.
    public func askOffersAgain() {
        told += 1
        settle()
    }
}

extension Session {
    /// What the application's core offers beyond the framework's own (`Core.offered`: the
    /// wiki's, where a query is explored) -> its answer, or nil; what went wrong is thrown
    /// (missing host data, such as `namespaces.json`). Asked of the core that has no graph,
    /// so it waits for no drawing. For a drawing: `said`.
    public func offered(_ name: String, _ args: [String]) async throws -> String? {
        try await room.ask { try $0.offered(name, args) }
    }

    /// The same for what is answered from the graph (what is near a page): asked of the core
    /// that has the copy's, which takes it up if it has not; where none is kept, of the one
    /// that has none, which says what it can.
    public func offeredByGraph(_ name: String, _ args: [String]) async throws -> String? {
        let core = await readied() ?? room
        return try await core.ask { try $0.offered(name, args) }
    }
}
