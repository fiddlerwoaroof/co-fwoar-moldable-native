import Foundation

// MARK: - Commands: the one loop, each in its turn

/// A command about to be run, as whatever issued it has it: a gesture's once the core has
/// said what the gesture runs.
struct Issued {
    let command: JSON
    var given: [String: JSON] = [:]
    /// Run for an address being shown: the address is its caller's to write.
    var fromAddress = false
}

extension Session {
    /// Run a command `[name arg ...]`; an argument naming a key of `given` is what
    /// it holds (a translator's "object": the presentation it fired on). A command the
    /// route table has a row for is shown at its address, as the browser's address
    /// follows it (unless it was run for an address).
    public func run(_ command: JSON, given: [String: JSON] = [:]) async {
        await run { _ in Issued(command: command, given: given) }
    }

    /// What the core made of a command, and what of it was taken up in its turn.
    private struct Ran {
        let issued: Issued
        let route: (path: String, history: String?)?
        let navigation: Int
        let out: JSON
        /// What is shown is as the command found it: the state it left has been taken.
        let stands: Bool
        /// It wants something first, or may not be run: it is not done.
        var pending = false
    }

    /// Run what `issue` gives, in its turn: the core is asked what it is (a gesture's
    /// command), what it does and where it is shown, and the state it leaves is taken before
    /// anything issued after it begins — two quick taps are two commands in the order of the
    /// taps, the second over what the first left. Its effects, which may take as long as a
    /// server does, are done after its turn.
    /// -> whether the command was done: run, its effects performed (not asked for in a
    /// sheet, not wanting an argument, not to be confirmed, not unavailable or unknown,
    /// and the core not failing).
    @discardableResult
    func run(_ issue: @MainActor (_ table: JSON) async throws -> Issued?) async -> Bool {
        do {
            guard let ran = try await inTurn({ try await begin(issue) }) else { return false }
            defer { if ran.route != nil, visit?.id == ran.navigation { visit = nil } }
            if let asking = ran.out["asking"] {
                await ask(asking, command: ran.issued.command, given: ran.issued.given, fromAddress: ran.issued.fromAddress)
                return false
            }
            if ran.pending { return false }
            notice = nil
            var shown = false
            for effect in ran.out["effects"]?.array ?? [] { shown = await perform(effect) || shown }
            if ran.out["changed"]?.bool == true, ran.stands, !shown {
                await redraw()
                if ran.route == nil { await syncStateQuery() }
            }
            if let route = ran.route { await arrived(at: route, navigation: ran.navigation) }
            return true
        } catch is CancellationError {
            return false
        } catch {
            notice = plainly(error)
            return false
        }
    }

    /// A routed command is done: what it showed is at its address, unless another navigation
    /// began meanwhile.
    private func arrived(at route: (path: String, history: String?), navigation mine: Int) async {
        await inTurn {
            guard mine == navigation else { return }
            let replaced = visit?.id == mine ? visit?.replaced : nil
            await addressed(replaced ?? route.path, history: route.history)
        }
    }

    private func begin(_ issue: @MainActor (JSON) async throws -> Issued?) async throws -> Ran? {
        guard let table = await tableInForce(), let issued = try await issue(table) else { return nil }
        // Only a command the frame's route table has a row for is routing — whatever the
        // rows are; no command is named here: it alone begins a navigation (on a phone,
        // what shows the page), and writes the address and the history when it ends — as
        // a visit of its own, so an effect may say where what it shows really is
        // (`shown(at:)`). A command with no row leaves the address, the history and the
        // navigation as they are.
        let route = issued.fromAddress ? nil : await routed(issued.command, given: issued.given, table: table)
        if route != nil {
            navigation += 1
            visit = Visit(id: navigation, query: [:])
        }
        var (out, stands) = (JSON.null, false)
        // (asked again where what is shown changed meanwhile: what it leaves is made of the
        // state it was asked over. Another document shown since keeps its own state)
        let name = name
        for _ in 0..<3 {
            let (state, tested, mode) = (state, applying, mode?.json)
            out = try await room.ask { core in
                guard let mode else {
                    return try core.run(table: table, command: issued.command, given: .object(issued.given), state: state, tested: tested)
                }
                return try core.run(
                    table: table, command: issued.command, given: .object(issued.given), state: state, tested: tested, mode: mode)
            }
            stands = self.name == name && self.state == state
            if stands || self.name != name { break }
        }
        var ran = Ran(issued: issued, route: route, navigation: navigation, out: out, stands: stands)
        ran.pending = await pending(out, issued)
        if out["mode"]?.bool == true, !ran.pending, out["asking"] == nil {
            // the tool's own: what it left is the tool's to do, all of it in this turn, so
            // the next command is over what this one came to
            await mode?.did(out)
            return Ran(issued: issued, route: route, navigation: navigation, out: [:], stands: false)
        }
        if !ran.pending, stands, out["asking"] == nil, let next = out["state"], case .document(var d) = displayed {
            d.state = next
            displayed = .document(d)
        }
        return ran
    }

    /// What the core said a command still needs before it can run — an argument wanted, a
    /// confirmation (a value asked for in a sheet is asked for after the turn: the server may
    /// draw it) — or that there is no such command: taken up -> whether it was (and the
    /// command is not run now).
    private func pending(_ out: JSON, _ issued: Issued) async -> Bool {
        if let wanting = out["wanting"] {
            await want(wanting, command: issued.command, given: issued.given, fromAddress: issued.fromAddress)
            return true
        }
        if let question = out["confirming"] {
            confirming = Confirming(
                question: question["question"]?.string ?? "", doc: question["doc"]?.string ?? "",
                values: (question["values"]?.array ?? []).map(\.text).filter { !$0.isEmpty },
                command: issued.command, given: issued.given, fromAddress: issued.fromAddress)
            notice = nil
            return true
        }
        if let off = out["disabled"] {
            // not run, whatever named it: said, since a gadget for it should not have been there
            notice =
                off["command"]?.string.flatMap(withheld)
                ?? "\(off["doc"]?.string ?? off["command"]?.string ?? "This"): not available here"
            return true
        }
        if let unknown = out["unknown"]?.string {
            notice = "no command \(unknown)"
            return true
        }
        return false
    }

    /// The address a command is shown at by the route table, and how it goes into the
    /// history -> nil where the table has no row for it.
    private func routed(_ command: JSON, given: [String: JSON], table: JSON) async -> (path: String, history: String?)? {
        guard let frame,
            let at = try? await room.ask({ try $0.executed(table: table, frame: frame, command: command, given: .object(given)) }),
            let path = at["path"]?.string
        else { return nil }
        return (path, at["history"]?.string)
    }

    /// A routed command's address written, as the browser's location is: a step in the
    /// history unless its row says to replace. (In its caller's turn.)
    func addressed(_ path: String, history: String?) async {
        if await applyHistory(
            from: historyState,
            op: ["op": "visit", "to": .string(path), "history": history.map(JSON.string) ?? .null]) == nil
        {
            address = path
        }
    }

    /// The state of the UI shown written into its address, where the address shown is its.
    private func syncStateQuery() async {
        await inTurn {
            guard case .document(let d) = displayed, let address, let table = commandTable else { return }
            let currentPath = String(address.prefix { $0 != "?" && $0 != "#" })
            let (shown, state, frame) = (d.name, d.state, frame)
            let query: String? = try? await room.ask { core in
                // what the address shows is the route table's to say, nothing else's
                let shows =
                    (frame.flatMap { try? core.address(table: table, frame: $0, path: currentPath) }
                        // (the address of no UI in particular shows the document that lists them)
                        .flatMap { try? core.document(shownBy: $0) }) == shown
                return shows ? try core.stateQuery(state) : nil
            }
            // (another address, or another state, since: the change that made it writes its own)
            guard let query, self.address == address, name == shown, self.state == state else { return }
            let nextPath = currentPath + (query.isEmpty ? "" : "?\(query)")
            if nextPath != address { await addressed(nextPath, history: nil) }
        }
    }
}
