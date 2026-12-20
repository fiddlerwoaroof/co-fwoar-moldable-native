import Foundation

// MARK: - A UI's tree fetched and shown: the server's, else the core's from the copy

extension Session {
    func fetchDocument(
        name: String,
        state: JSON,
        scroll: ScreenScrollState,
        arriving: Bool = false,
        onRetry: @escaping @MainActor @Sendable () async -> Void
    ) async {
        generation += 1
        let mine = generation
        loading = true
        self.arriving = arriving
        // a UI arrived at afresh — not the one shown, shown again (as the browser's drawing
        // kept by its difference) — has its accepting views start empty (`clearShown`)
        let fresh = arriving && name != self.name
        defer {
            if mine == generation {
                loading = false
                self.arriving = false
            }
        }
        let start = ContinuousClock.now
        let atHand = arriving ? await showAtHand(name: name, state: state, scroll: scroll, since: start, fresh: fresh) : nil
        guard mine == generation else { return }
        // the objects the server is still to be asked about (the tested translators)
        let asked = atHand.map(unanswered) ?? []
        do {
            let tree = try await drawn(name: name, state: state, over: held(name))
            guard mine == generation else { return }
            let came = Came(tree: tree, scroll: scroll, start: start, arriving: arriving, fresh: fresh, name: name, state: state)
            await took(came, over: atHand, asked: asked, drawing: mine)
        } catch {
            guard mine == generation else { return }
            // (shown already, from what was fetched ahead: it stays, its translators
            // answered from the copy)
            guard atHand == nil else { return await tested(fromCopy: asked, drawing: mine) }
            await drawFromCopy(name: name, state: state, scroll: scroll, since: start, after: error)
            if mine == generation { retry = onRetry }
        }
    }

    /// A tree the server drew, as it came.
    private struct Came {
        let tree: PaneTree
        let scroll: ScreenScrollState
        let start: ContinuousClock.Instant
        let arriving: Bool
        let fresh: Bool
        let name: String
        let state: JSON
    }

    /// The server's tree kept, and shown — in place of one shown meanwhile from what was
    /// fetched ahead (`atHand`, of which `asked` is still to be answered) only where it differs.
    private func took(
        _ came: Came, over atHand: PaneTree?, asked: [String], drawing mine: Int
    ) async {
        let (tree, name, state) = (came.tree, came.name, came.state)
        let fetched = RequestLog.since(came.start)
        keep(name, tree)
        var asked = asked
        if let atHand {
            if !atHand.sameDrawing(as: tree), case .document(let now) = displayed {
                asked = await shown(name: name, tree, scroll: now.scroll, drawing: mine)
            }
        } else {
            asked = await shown(
                name: name, tree, scroll: came.scroll, arriving: came.arriving, fresh: came.fresh, drawing: mine)
        }
        guard mine == generation else { return }
        if atHand == nil { logDrawn(name, state, fetch: fetched, since: came.start) }
        if came.arriving { ahead.begin(from: tree, shown: Ahead.key(name, state), in: self) }
        // the tree is shown: what its gestures run is asked for without anything waiting on it
        answering = Task { [weak self] in await self?.answer(name: name, asked, drawing: mine) }
    }

    /// The tree of the same UI being shown, drawn by the server: its panes are held, and
    /// a drawing of it again is sent without those still the same.
    private func held(_ name: String) -> PaneTree? {
        guard case .document(let d) = displayed, d.name == name, !d.offline else { return nil }
        return d.tree
    }

    /// A UI's tree from the server: asked for again without the panes held (`held`'s,
    /// by their tokens), those put back; the whole tree where it holds none, or where
    /// one left out is not there to put back.
    private func drawn(name: String, state: JSON, over held: PaneTree?) async throws -> PaneTree {
        if let held, let known = held.tokens,
            let tree = try await transport.panes(name: name, state: state, known: known).reusing(held)
        {
            return tree
        }
        return try await transport.panes(name: name, state: state)
    }

    /// The objects of a tree whose tested translators are still to be answered: those it
    /// shows, where its table has a translator that asks the graph.
    private func unanswered(_ tree: PaneTree) -> [String] {
        let asks = (tree.table["translators"]?.array ?? []).contains { $0["tested"]?.bool == true }
        return asks ? tree.objects : []
    }

    /// The tested translators of the tree shown, answered by the server for `objects`
    /// (the graph as it is now); where it cannot be asked — a transport with no server,
    /// a server out of reach or one that refuses — by the core over the copy.
    private func answer(name: String, _ objects: [String], drawing mine: Int) async {
        guard !objects.isEmpty else { return }
        // (with the state shown: the commands that say :when are answered again too)
        let said = try? await transport.applicable(name: name, objects: objects, state: state)
        guard mine == generation else { return }
        if let said, said.object != nil {
            await tested(said, drawing: mine)
        } else {
            await tested(fromCopy: objects, drawing: mine)
        }
    }

    /// The tested translators answered by the core, over the copy of the graph: the one that
    /// drew the tree shown, where one did.
    private func tested(fromCopy objects: [String], drawing mine: Int) async {
        guard mine == generation, !objects.isEmpty, let source = tree?.source, let ui = drawnUI, let graph = await core(drawing: ui)
        else { return }
        let (state, frame) = (state, frame)
        guard mine == generation,
            let said = try? await graph.ask({ try $0.applicable(source: source, objects: objects, state: state, frame: frame) }),
            mine == generation
        else { return }
        await tested(said, drawing: mine)
    }

    /// The answer taken: what the presentations shown were told a gesture runs is asked again.
    /// Asked with the state, it also said which commands that have a `:when` apply
    /// ("commands"): kept apart from the translators' answers (`Document.holds`).
    private func tested(_ said: JSON, drawing mine: Int) async {
        var translators = said.object ?? [:]
        let holds = translators.removeValue(forKey: "commands").flatMap { $0.object == nil ? nil : $0 }
        let answered = JSON.object(translators)
        guard case .document(let now) = displayed, now.tested != answered || (holds != nil && now.holds != holds) else { return }
        await document(while: mine == generation) { d in
            d.tested = answered
            if let holds { d.holds = holds }
        }
    }

    /// Another screen gone to: what was fetched ahead of the one being left is dropped —
    /// but for this one's tree, if it is there. It is shown at once (the server is still
    /// asked: its answer takes the tree's place only where it differs) -> the tree, or nil.
    private func showAtHand(
        name: String, state: JSON, scroll: ScreenScrollState, since start: ContinuousClock.Instant, fresh: Bool
    ) async -> PaneTree? {
        guard let atHand = ahead.take(name: name, state: state) else { return nil }
        let mine = generation
        // (its tested translators are answered once the server has been asked for the tree)
        await shown(name: name, atHand, scroll: scroll, arriving: true, fresh: fresh, drawing: mine)
        guard mine == generation else { return nil }
        loading = false
        arriving = false
        logDrawn(name, state, fetch: 0, since: start)
        return atHand
    }

    /// The server did not answer: the tree drawn by the core from the copy, where there
    /// is one, and what went wrong said.
    private func drawFromCopy(
        name: String, state: JSON, scroll: ScreenScrollState, since start: ContinuousClock.Instant, after error: Error
    ) async {
        let mine = generation
        let graph = await readied()
        guard mine == generation else { return }
        let source = graph == nil ? nil : await kept(source: name)
        guard mine == generation else { return }
        guard let graph, let source else {
            notice = "Couldn't show this. \(plainly(error))"
            return
        }
        do {
            let frame = frame
            var tree = try await graph.ask { try $0.panes(source: source, state: state, frame: frame) }
            guard mine == generation else { return }
            tree.source = source
            let asked = await shown(name: name, tree, from: graph, scroll: scroll, arriving: arriving, drawing: mine)
            guard mine == generation else { return }
            logDrawn(name, state, fetch: nil, since: start)
            notice = offlineNotice(error)
            await tested(fromCopy: asked, drawing: mine)
        } catch {
            guard mine == generation else { return }
            notice = "Couldn't draw this from the offline copy. \(plainly(error))"
        }
    }

    private func logDrawn(_ name: String, _ state: JSON, fetch: Double?, since start: ContinuousClock.Instant) {
        RequestLog.drawn(
            name, state: state, fetch: fetch, total: RequestLog.since(start),
            sinceTap: visit.map { RequestLog.since($0.started) })
    }

    /// A tree to show: its state taken -> the objects its tested translators are still
    /// to be answered for (`answer`, `tested(fromCopy:)`). Until they are, the same UI
    /// drawn again keeps the answers it had (most of its objects are the same ones);
    /// another UI's has none, and its tested translators do not apply yet. `graph`: the core
    /// that drew it from the copy, nil where the server did.
    @discardableResult
    private func shown(
        name: String, _ tree: PaneTree, from graph: CoreRoom? = nil, scroll: ScreenScrollState, arriving: Bool = false, fresh: Bool = false,
        drawing mine: Int
    ) async -> [String] {
        let asked = unanswered(tree)
        var nextTested: JSON = [:]
        // (what was said of its commands is not kept: that was of another state, and
        // this tree came with the answer for its own)
        if !asked.isEmpty, case .document(let before) = displayed, before.name == name { nextTested = before.tested }
        var document = DisplayedScreen.Document(
            name: name, state: tree.state, tree: tree, offline: graph != nil, tested: nextTested, scroll: scroll)
        document.graph = graph
        let next = DisplayedScreen.document(document)
        let clearing = fresh ? await startingClears(tree) : nil
        await once(while: mine == generation) {
            ($0.displayed, $0.arriving) = (next, arriving)
        } _: {
            if let clearing {
                clear(clearing)
                forgetHeldFiles()
            }
            if asking == nil { release { $0.hasPrefix("form:") } }
            displayed = next
        }
        return asked
    }
}
