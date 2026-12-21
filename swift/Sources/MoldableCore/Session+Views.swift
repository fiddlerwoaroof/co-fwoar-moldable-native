import Foundation

// MARK: - A view an inspector left pending

extension Session {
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

    /// The pane of a view its inspector left pending (`entry`: one of the inspector's
    /// "views", with no "pane"), chosen now -> the pane, or nil where the object has no
    /// such view any more. `drawn` is the UI the inspector is in: the one shown, or one in
    /// a sheet. What to do for it is the core's to say: it has the pane, or it says what to
    /// ask the server, or — the UI drawn from the copy — it makes it. A server out of reach
    /// leaves the copy, as for a tree; one that refuses is not gone around. Nothing of
    /// what is shown is drawn again, and no address or history entry is made.
    public func view(_ entry: JSON, in drawn: DrawnUI? = nil) async throws -> JSON? {
        guard let ui = drawn ?? drawnUI else { return nil }
        let told = ui.json()
        // (made where drawings are, so no tap waits for it; asked and answered of the same
        // core, which holds the components the answer names)
        let drawer = ui.graph ?? graph
        let asked = try await drawer.ask { try $0.viewAsked(in: told, entry) }
        let shown = drawn == nil ? drawing : nil
        if asked["view"] != nil { return await took(asked, of: ui, drawing: shown) }
        guard let request = asked["request"] else { return await took(try await fromCopy(entry, in: ui), of: ui, drawing: shown) }
        // (the server waited on `patience` at most where the copy can make the view: then it is
        // the copy's — facts#6191e5bc)
        let transport = transport
        let asking = Task { () -> Result<JSON, Error> in
            do { return .success(try await transport.view(request)) } catch { return .failure(error) }
        }
        let copyMakes = drawsFirst && hasGraph && ui.source != nil
        guard let answered = copyMakes ? await Self.within(patience, asking) : await asking.value else {
            return await took(try await fromCopy(entry, in: ui), of: ui, drawing: shown)
        }
        do {
            let answer = try answered.get()
            // what came with it for the copy (the wiki's texts), as with a tree
            keep(ui.name, PaneTree(.object((answer.object ?? [:]).filter { ["texts", "like"].contains($0.key) })))
            return await took(try await drawer.ask { try $0.viewAnswered(in: told, entry, answer) }, of: ui, drawing: shown)
        } catch let refused as HTTPTransport.Refused {
            throw refused
        } catch {
            try Task.checkCancellation()
            guard await source(of: ui) != nil, await core(drawing: ui) != nil else { throw error }
            return await took(try await fromCopy(entry, in: ui), of: ui, drawing: shown)
        }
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
        var said = ui.offline ? nil : try? await transport.applicable(name: ui.name, objects: objects, state: ui.state)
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
