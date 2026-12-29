import Foundation
import os

// MARK: - A view an inspector left pending

extension Session {
    /// A view the server did not answer for within `viewWait`, the copy having none.
    public struct ViewNotAnswered: Error, CustomStringConvertible {
        public let wait: Duration
        public var description: String {
            "The server hasn't answered in \(wait.components.seconds) seconds (is the connection slow?)."
        }
    }

    /// The UI shown, as a view in it is asked for; nil where no document is shown.
    public var drawnUI: DrawnUI? {
        guard case .document(let d) = displayed, let tree = d.tree else { return nil }
        var drawn = DrawnUI(name: d.name, tree: tree, offline: d.offline)
        drawn.graph = d.graph
        return drawn
    }

    /// Which drawing is shown: another whenever a tree is shown in place of the last (a
    /// view asked for in it is then asked for again), nil where no document is.
    public var drawing: Int? {
        if case .document(let d) = displayed { return d.drawing }
        return nil
    }

    static let views = Logger(subsystem: "co.fwoar.moldable", category: "views")

    /// The pane of a view its inspector left pending (`entry`: one of the inspector's
    /// "views", with no "pane"), chosen now -> the pane, or nil where the object has no
    /// such view any more. `drawn` is the UI the inspector is in: the one shown, or one in
    /// a sheet. What to do for it is the core's to say: it has the pane, or it says what to
    /// ask the server, or — the UI drawn from the copy — it makes it. A server out of reach
    /// leaves the copy, as for a tree; one that refuses is not gone around. Nothing of
    /// what is shown is drawn again, and no address or history entry is made.
    ///
    /// It always ends (ticket:8b8ad441): `viewWait` at most, and then `ViewNotAnswered`
    /// is thrown, to be said with a way to ask again. Logged (category views).
    public func view(_ entry: JSON, in drawn: DrawnUI? = nil) async throws -> JSON? {
        let what = Self.naming(entry)
        let start = ContinuousClock.now
        let making = Task { try await self.making(entry, in: drawn, what) }
        let wait = viewWait
        let made = await withTaskCancellationHandler {
            await Self.within(wait, Task { await making.result })
        } onCancel: {
            making.cancel()
        }
        if let made { return try made.get() }
        try Task.checkCancellation()
        making.cancel()
        Self.views.error("\(what, privacy: .public) · given up after \(RequestTiming.ms(RequestLog.since(start)), privacy: .public)")
        throw ViewNotAnswered(wait: wait)
    }

    /// A pending view, for the log: "<view> of <object>".
    private static func naming(_ entry: JSON) -> String {
        let pending = entry["pending"]
        return "\(pending?["view"]?.string ?? "?") of \(pending?["object"]?.string ?? "?")"
    }

    private func making(_ entry: JSON, in drawn: DrawnUI?, _ what: String) async throws -> JSON? {
        guard let ui = drawn ?? drawnUI else { return nil }
        let told = ui.json()
        // (made where drawings are, so no tap waits for it; asked and answered of the same
        // core, which holds the components the answer names)
        let drawer = ui.graph ?? graph
        let asked = try await drawer.ask { try $0.viewAsked(in: told, entry) }
        let shown = drawn == nil ? drawing : nil
        if asked["view"] != nil {
            Self.views.info("\(what, privacy: .public) · kept")
            return await took(asked, of: ui, drawing: shown)
        }
        guard let request = asked["request"] else {
            Self.views.info("\(what, privacy: .public) · drawn from the copy, as the UI was")
            return await took(try await fromCopy(entry, in: ui), of: ui, drawing: shown)
        }
        Self.views.info("\(what, privacy: .public) · asked of the server")
        // The server's answer is made into the view, and kept, whenever it comes — though
        // the copy drew the view first, or whoever asked has gone (its tab left, the UI
        // drawn again): asked for again, the view is at hand.
        let start = ContinuousClock.now
        let transport = transport
        let answering = Task { () -> Result<JSON, Error> in
            do {
                let answer = try await transport.view(request)
                // what came with it for the copy (the wiki's texts), as with a tree
                self.keep(ui.name, PaneTree(.object((answer.object ?? [:]).filter { ["texts", "like"].contains($0.key) })))
                let made = try await drawer.ask { try $0.viewAnswered(in: told, entry, answer) }
                Self.views.info("\(what, privacy: .public) · answered in \(RequestTiming.ms(RequestLog.since(start)), privacy: .public)")
                return .success(made)
            } catch {
                let after = RequestTiming.ms(RequestLog.since(start))
                Self.views.error(
                    "\(what, privacy: .public) · not answered after \(after, privacy: .public): \(plainly(error), privacy: .public)")
                return .failure(error)
            }
        }
        // (the server is waited on `patience` at most where the copy can make the view:
        // then it is the copy's — facts#6191e5bc)
        let copyMakes = drawsFirst && hasGraph && ui.source != nil
        if copyMakes, await Self.within(patience, answering) == nil {
            try Task.checkCancellation()
            return try await first(answering, orCopy: entry, in: ui, drawing: shown, what)
        }
        return try await settled(await answering.value, entry, in: ui, drawing: shown, what)
    }

    /// What the server answered: the view, or — the server out of reach, the copy making
    /// it — the copy's. Where the copy has no such view, what went wrong is said: the
    /// copy lacks what the server lays over its graph, and "no such view" would be false.
    private func settled(
        _ answered: Result<JSON, Error>, _ entry: JSON, in ui: DrawnUI, drawing shown: Int?, _ what: String
    ) async throws -> JSON? {
        switch answered {
        case .success(let made): return await took(made, of: ui, drawing: shown)
        case .failure(let refused as HTTPTransport.Refused): throw refused
        case .failure(let error):
            try Task.checkCancellation()
            guard await source(of: ui) != nil, await core(drawing: ui) != nil else { throw error }
            let made = try await fromCopy(entry, in: ui)
            guard made["view"] != nil else { throw error }
            Self.views.info("\(what, privacy: .public) · the copy's: the server out of reach")
            return await took(made, of: ui, drawing: shown)
        }
    }

    /// The server past `patience`: the copy's view where it makes one (it is drawn
    /// first), else the server's when it comes — whichever is first. The copy may lack
    /// the object (what the server lays over its graph), or be slow to load.
    private func first(
        _ answering: Task<Result<JSON, Error>, Never>, orCopy entry: JSON, in ui: DrawnUI, drawing shown: Int?,
        _ what: String
    ) async throws -> JSON? {
        enum Came: Sendable {
            case copy(JSON?)
            case server(Result<JSON, Error>)
        }
        let (came, say) = AsyncStream.makeStream(of: Came.self)
        let copying = Task { say.yield(.copy(try? await self.fromCopy(entry, in: ui))) }
        let serving = Task { say.yield(.server(await answering.value)) }
        defer {
            copying.cancel()
            serving.cancel()
            say.finish()
        }
        var copyHasNone = false
        var failed: Error?
        for await one in came {
            switch one {
            case .copy(let made?) where made["view"] != nil:
                Self.views.info("\(what, privacy: .public) · drawn first from the copy, the server slow")
                return await took(made, of: ui, drawing: shown)
            case .copy:
                if let failed { throw failed }
                copyHasNone = true
                Self.views.info("\(what, privacy: .public) · not in the copy: the server waited for")
            case .server(.success(let made)):
                return await took(made, of: ui, drawing: shown)
            case .server(.failure(let error)):
                if error is HTTPTransport.Refused || copyHasNone { throw error }
                failed = error
            }
        }
        throw CancellationError()
    }

    /// The view made by the core, over the copy of the graph.
    private func fromCopy(_ entry: JSON, in ui: DrawnUI) async throws -> JSON {
        guard let graph = await core(drawing: ui), let source = await source(of: ui) else {
            throw Core.Failure(description: "this view is not in the offline copy")
        }
        return try await graph.ask { try $0.viewDrawn(in: ui.json(withSource: source), entry) }
    }

    private func source(of ui: DrawnUI) async -> String? {
        if let source = ui.source { return source }
        return await kept(source: ui.name)
    }

    /// The core with the graph a UI is drawn over: the one that drew it, else the copy's now.
    func core(drawing ui: DrawnUI) async -> CoreRoom? {
        if let graph = ui.graph { return graph }
        return await readied()
    }

    /// A view made: its pane, and — in the UI shown — what its gestures and gadgets run
    /// asked about its objects, without the view waiting on it.
    private func took(_ made: JSON, of ui: DrawnUI, drawing shown: Int?) async -> JSON? {
        let objects = (made["objects"]?.array ?? []).compactMap(\.string)
        if let shown, shown == drawing, !objects.isEmpty, asksOfObjects {
            Task { [weak self] in await self?.answerView(objects, of: ui, drawing: shown) }
        }
        let pane = made["view"]?["pane"]
        await ready(pane)
        return pane
    }

    /// Does the table shown have a translator or a command that asks the graph about an object?
    private var asksOfObjects: Bool {
        (tree?.table["translators"]?.array ?? []).contains { $0["tested"]?.bool == true }
            || (tree?.table["commands"]?.object ?? [:]).values.contains { $0["about"] != nil }
    }

    private func answerView(_ objects: [String], of ui: DrawnUI, drawing mine: Int) async {
        let ours = ui.offline || (tree?.isTheDevices == true && hasGraph)
        var said = ours ? nil : try? await transport.applicable(name: ui.name, objects: objects, state: ui.state)
        guard mine == drawing else { return }
        if said?.object == nil, let graph = await core(drawing: ui), let source = ui.source {
            let frame = frame
            said = try? await graph.ask { try $0.applicable(source: source, objects: objects, state: ui.state, frame: frame) }
            guard mine == drawing else { return }
        }
        guard let said, said.object != nil, case .document(let now) = displayed, now.viewsTested.answers(with: said) != now.viewsTested
        else { return }
        await document(while: mine == drawing) { $0.viewsTested = $0.viewsTested.answers(with: said) }
    }
}
