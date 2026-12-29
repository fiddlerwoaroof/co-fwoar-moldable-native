import Foundation

// MARK: - A UI's tree drawn and shown: the device's from the copy at once, the server's reconciling

// Local first (facts#642deea1; and nothing the person does waits on the server,
// facts#6191e5bc). A tree is asked of the server and, at the same time, of the core over
// the copy kept; whichever is ready first is shown:
//
// - the core's, where the copy holds what it needs (`copyHolds`): shown at once, and the
//   server's, when it comes, is compared with it (`PaneTree.sameDrawing`: the trees
//   compared as values, but for what came with them and the panes' tokens) — nothing is
//   drawn again, nor flickers, where they are the same; where it differs what is drawn
//   stays and a note says the page has changed (`changed`; facts#8d71877c: what is shown
//   is never drawn again by itself), and the copy is asked for again (`copyDiffered`);
// - the server's, where it comes first (the copy's graph not loaded yet, a long page);
// - a tree fetched ahead (`Ahead`), shown at once and reconciled the same way;
// - where the copy cannot draw it whole, the server's is waited for `patience` at most,
//   and the copy's drawing is shown then anyway (a page drawn without its text), the
//   server's still reconciling — and drawn when it comes: what was shown was waiting on
//   it, and that is no reload;
// - the server failing, the copy's drawing is what is shown, said to be offline.
//
// What reconciles is `reconciling`, behind what is shown: `show` and `redraw` end when a
// tree is shown, so an address followed is written then and the next tap is not held.
// Which of keeping, drawing and noting a drawing come underneath is the core's to say
// (`underneath`, interact/underneath); `reload` shows what was noted.

/// What is shown has changed underneath it, and is kept (`Session.changed`): what the note
/// says, the command its gadget names and that gadget's label — the core's words
/// (interact/changed-note) — and the drawing that came, which `reload` shows.
public struct Changed: Sendable, Equatable {
    public let text: String
    public let label: String
    /// The command the note's gadget runs: the global table's `reload`.
    public let command: String
    let name: String
    let state: JSON
    let tree: PaneTree

    init(_ said: JSON, name: String, state: JSON, tree: PaneTree) {
        text = said["text"]?.string ?? "This page has changed."
        label = said["label"]?.string ?? "Reload"
        command = said["command"]?.string ?? "reload"
        (self.name, self.state, self.tree) = (name, state, tree)
    }
}

extension Session {
    func fetchDocument(
        name: String,
        state: JSON,
        scroll: ScreenScrollState,
        arriving: Bool = false,
        fromServer: Bool = false,
        onRetry: @escaping @MainActor @Sendable () async -> Void
    ) async {
        generation += 1
        let mine = generation
        // (a drawing asked for now is later than what came underneath the one shown)
        changed = nil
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
        let asking = TreeAsked(
            name: name, state: state, scroll: scroll, start: start, arriving: arriving, fresh: fresh, fromServer: fromServer)
        let atHand = arriving ? await showAtHand(name: name, state: state, scroll: scroll, since: start, fresh: fresh) : nil
        guard mine == generation else { return }
        // the server asked now, whatever is shown meanwhile
        let over = panesHeld(name)
        let server = Task { [weak self] () -> Answered in
            guard let self else { return .failure(CancellationError()) }
            do { return .success(try await self.drawn(name: name, state: state, over: over)) } catch { return .failure(error) }
        }
        if let atHand {
            reconcile(asking, server, over: Early(tree: atHand), drawing: mine, onRetry: onRetry)
            return
        }
        switch await first(asking, server, drawing: mine) {
        case .server(.success(let tree)):
            guard mine == generation else { return }
            await took(Came(asking, tree: tree), drawing: mine)
        case .server(.failure(let error)):
            guard mine == generation else { return }
            await drawFromCopy(name: name, state: state, scroll: scroll, since: start, after: error)
            if mine == generation { retry = onRetry }
        case .copy(let tree, let graph, let whole):
            guard mine == generation else { return }
            let asked = await shown(
                name: name, tree, from: graph, offline: false, scroll: scroll, arriving: arriving, fresh: fresh, drawing: mine)
            guard mine == generation else { return }
            loading = false
            self.arriving = false
            logDrawn(name, state, fetch: nil, since: start)
            reconcile(asking, server, over: Early(tree: tree, graph: graph, whole: whole, asked: asked), drawing: mine, onRetry: onRetry)
        case .overtaken:
            return
        }
    }

    typealias Answered = Result<PaneTree, Error>

    /// What a tree is being asked for.
    struct TreeAsked {
        let name: String
        let state: JSON
        let scroll: ScreenScrollState
        let start: ContinuousClock.Instant
        let arriving: Bool
        let fresh: Bool
        /// Asked of the server alone, the copy not drawn first (a reload).
        var fromServer = false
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

        init(_ asking: TreeAsked, tree: PaneTree) {
            self.tree = tree
            (scroll, start, arriving, fresh, name, state) =
                (asking.scroll, asking.start, asking.arriving, asking.fresh, asking.name, asking.state)
        }
    }

    /// Which drawing of a tree was ready first.
    enum First {
        /// The server's answer (or its failure).
        case server(Answered)
        /// The core's from the copy, by the core that holds it; `whole`: the copy held all
        /// it needs (else it was shown after `patience`, the server not answering).
        case copy(PaneTree, CoreRoom, whole: Bool)
        /// Another drawing began meanwhile.
        case overtaken
    }

    private enum Arrival: Sendable {
        case server
        case copy(PaneTree?, CoreRoom?)
        case patience
    }

    /// The server's answer and the core's drawing from the copy, raced: whichever is ready
    /// first. The copy's, where it cannot draw the tree whole, only once `patience` has
    /// passed with no answer.
    private func first(_ asking: TreeAsked, _ server: Task<Answered, Never>, drawing mine: Int) async -> First {
        guard !asking.fromServer, drawsFirst, hasGraph, cache != nil else { return .server(await server.value) }
        let (arrivals, arrived) = AsyncStream.makeStream(of: Arrival.self)
        let waiting = Task {
            _ = await server.value
            arrived.yield(.server)
        }
        let whole = Task { [weak self] in
            let drawn = try? await self?.fromCopy(asking.name, asking.state, whole: true)
            arrived.yield(.copy(drawn?.tree, drawn?.graph))
        }
        let patience = Task { [patience] in
            try? await Task.sleep(for: patience)
            if !Task.isCancelled { arrived.yield(.patience) }
        }
        defer {
            arrived.finish()
            waiting.cancel()
            patience.cancel()
            whole.cancel()
        }
        var late = false
        for await arrival in arrivals {
            guard mine == generation else { return .overtaken }
            switch arrival {
            case .server:
                return .server(await server.value)
            case .copy(let tree?, let graph?):
                return .copy(tree, graph, whole: !late)
            case .copy:
                // (the copy cannot draw it whole: the server, or patience)
                continue
            case .patience:
                guard !late else { continue }
                late = true
                Task { [weak self] in
                    let drawn = try? await self?.fromCopy(asking.name, asking.state, whole: false)
                    arrived.yield(.copy(drawn?.tree, drawn?.graph))
                }
            }
        }
        return .overtaken
    }

    /// The core's drawing of a UI from the copy -> nil where there is none (no copy, no
    /// source kept) or, `whole`, where the copy lacks what it needs; throws where the core
    /// fails to draw it.
    func fromCopy(_ name: String, _ state: JSON, whole: Bool) async throws -> (tree: PaneTree, graph: CoreRoom)? {
        if whole, let copyHolds, !(await copyHolds(name, state)) { return nil }
        guard let graph = await readied(), let source = await kept(source: name) else { return nil }
        let frame = frame
        var tree = try await graph.ask { try $0.panes(source: source, state: state, frame: frame) }
        tree.source = source
        return (tree, graph)
    }

    /// A tree shown before the server's answer: drawn by `graph` from the copy (`whole`: the
    /// copy held all it needed), or — `graph` nil — fetched ahead; `asked`, the objects its
    /// tested translators are still to be answered for (nil: all it shows).
    private struct Early {
        let tree: PaneTree
        var graph: CoreRoom?
        var whole = true
        var asked: [String]?
    }

    /// The server asked behind a tree shown before its answer (`early`), in `reconciling`:
    /// its answer is compared with the tree, and where it differs it is offered (`came`),
    /// not drawn over it; its failure leaves it, said to be offline.
    private func reconcile(
        _ asking: TreeAsked, _ server: Task<Answered, Never>, over early: Early, drawing mine: Int,
        onRetry: @escaping @MainActor @Sendable () async -> Void
    ) {
        let (shown, graph, whole) = (early.tree, early.graph, early.whole)
        let asked = early.asked ?? unanswered(shown)
        reconciling = Task { [weak self] in
            let answered = await server.value
            guard let self, mine == self.generation else { return }
            switch answered {
            case .success(let tree):
                let fetched = RequestLog.since(asking.start)
                self.keep(asking.name, tree)
                let same = shown.sameDrawing(as: tree)
                // the same drawing: nothing is drawn again; what a redraw names the panes held
                // by is the server's
                if same { self.served = (asking.name, tree) }
                let asked = same ? asked : await self.came(tree, of: asking.name, whole: whole, asked, drawing: mine)
                guard mine == self.generation else { return }
                if graph != nil {
                    if asking.arriving { self.ahead.drewFirst(asking.name, replaced: !same) }
                    // a drawing the copy held all of, and still not the server's: the copy is older
                    if !same, whole { self.copyDiffered() }
                }
                Self.reconciled(asking, same: same, fetch: fetched, drawnFromCopy: graph != nil)
                if asking.arriving { self.ahead.begin(from: tree, shown: Ahead.key(asking.name, asking.state), in: self) }
                self.answering = Task { [weak self] in await self?.answer(name: asking.name, asked, drawing: mine) }
            case .failure(let error):
                // (shown already: it stays, said to be the copy's, its translators answered from the copy)
                if graph != nil || !(error is CancellationError) {
                    self.markOffline()
                    self.notice = self.offlineNotice(error)
                    self.retry = onRetry
                }
                await self.tested(fromCopy: asked, drawing: mine)
            }
        }
    }

    /// The server's tree of what is shown came, and is another drawing: kept and said to have
    /// changed, or — nothing whole of it shown yet — drawn, as the core says (facts#8d71877c)
    /// -> the objects whose tested translators are still to be answered.
    private func came(_ tree: PaneTree, of name: String, whole: Bool, _ asked: [String], drawing mine: Int) async -> [String] {
        guard case .document(let now) = displayed, now.name == name else { return asked }
        let said = await underneath(shown: true, whole: whole, same: false)
        guard mine == generation else { return asked }
        if said["do"]?.string == "note" {
            changed = Changed(said, name: now.name, state: now.state, tree: tree)
            return asked
        }
        return await shown(name: name, tree, scroll: now.scroll, drawing: mine)
    }

    /// What a port does with a drawing of what it shows that nobody asked for, as the core
    /// says (`Core.underneath`) -> {"do": "keep" | "draw" | "note", …}. The core failing,
    /// what is drawn is kept and said to have changed: nothing being typed is drawn over.
    func underneath(shown: Bool, whole: Bool, same: Bool?, own: Bool = false) async -> JSON {
        if let said = try? await room.ask({ try $0.underneath(shown: shown, whole: whole, same: same, own: own) }) { return said }
        return same == true ? ["do": "keep"] : ["do": "note", "text": "This page has changed.", "command": "reload", "label": "Reload"]
    }

    /// What is shown may have changed underneath it — the application was told so (a
    /// rebuild of the server's graph has ended) — so the server is asked for it again: where
    /// its drawing is another, what is drawn stays and `changed` says so (facts#8d71877c),
    /// as the core says — drawn, where it is the session's own doing (`own`: the rebuild a
    /// write of its own began, facts#fb0046ce). Nothing is asked while a drawing is under
    /// way (its answer is newer).
    public func askUnderneath(own: Bool = false) async {
        guard case .document(let now) = displayed, let drawn = now.tree, !loading else { return }
        let mine = generation
        guard let fresh = try? await transport.panes(name: now.name, state: now.state),
            mine == generation, !loading, case .document(let still) = displayed,
            still.name == now.name, still.state == now.state, still.tree == drawn
        else { return }
        keep(now.name, fresh)
        let same = drawn.sameDrawing(as: fresh)
        let said = await underneath(shown: true, whole: true, same: same, own: own)
        guard mine == generation, case .document(let current) = displayed, current.tree == drawn else { return }
        switch said["do"]?.string {
        case "note": changed = Changed(said, name: now.name, state: now.state, tree: fresh)
        case "draw":
            changed = nil
            let asked = await shown(name: now.name, fresh, scroll: current.scroll, drawing: mine)
            answering = Task { [weak self] in await self?.answer(name: now.name, asked, drawing: mine) }
        default: break
        }
    }

    /// The `reload` effect: what is shown, as it now is — the drawing that came underneath
    /// it (`changed`), shown in its place at once; where none is waiting, the server's,
    /// asked for (not the copy's first: that is what it is to be told from) -> whether a
    /// tree was drawn.
    func reload() async -> Bool {
        guard case .document(let now) = displayed else {
            changed = nil
            return false
        }
        let waiting = changed
        changed = nil
        if let waiting, waiting.name == now.name, waiting.state == now.state {
            generation += 1
            let mine = generation
            let asked = await shown(name: now.name, waiting.tree, scroll: now.scroll, drawing: mine)
            guard mine == generation else { return true }
            answering = Task { [weak self] in await self?.answer(name: now.name, asked, drawing: mine) }
            return true
        }
        await fetchDocument(name: now.name, state: now.state, scroll: now.scroll, fromServer: true) { [weak self] in
            await self?.redraw()
        }
        return true
    }

    private static func reconciled(_ asking: TreeAsked, same: Bool, fetch: Double, drawnFromCopy: Bool) {
        let what = drawnFromCopy ? "drawn from the copy" : "fetched ahead"
        let line = [
            "reconciled \(asking.name) \(asking.state.serialized.prefix(80))", what,
            "the server's \(same ? "the same" : "differed")", "answered \(RequestTiming.ms(fetch))",
        ]
        RequestLog.drawings.info("\(line.joined(separator: " · "), privacy: .public)")
    }

    /// A drawing from the copy, the copy holding all it needed, was not the server's: the
    /// copy is asked for again behind what is shown (by its version: unchanged, nothing is
    /// sent) — once in `copyRenewal` at most.
    func copyDiffered() {
        let now = ContinuousClock.now
        if let at = copyRenewedAt, now - at < copyRenewal { return }
        copyRenewedAt = now
        Task { [weak self] in await self?.sync(quietly: true) }
    }

    /// The server's tree kept, and shown.
    private func took(_ came: Came, drawing mine: Int) async {
        let (tree, name, state) = (came.tree, came.name, came.state)
        let fetched = RequestLog.since(came.start)
        keep(name, tree)
        let asked = await shown(name: name, tree, scroll: came.scroll, arriving: came.arriving, fresh: came.fresh, drawing: mine)
        guard mine == generation else { return }
        logDrawn(name, state, fetch: fetched, since: came.start)
        if came.arriving { ahead.begin(from: tree, shown: Ahead.key(name, state), in: self) }
        // the tree is shown: what its gestures run is asked for without anything waiting on it
        answering = Task { [weak self] in await self?.answer(name: name, asked, drawing: mine) }
    }

    /// The tree of the same UI being shown, drawn by the server: its panes are held, and
    /// a drawing of it again is sent without those still the same. Where what is shown was
    /// drawn from the copy, the server's same drawing of it, if it said so (`served`).
    private func panesHeld(_ name: String) -> PaneTree? {
        guard case .document(let d) = displayed, d.name == name, !d.offline, let tree = d.tree else { return nil }
        if d.graph == nil { return tree }
        guard let served, served.name == name, served.tree.sameDrawing(as: tree) else { return nil }
        return served.tree
    }

    /// A UI's tree from the server: asked for again without the panes held (`held`'s,
    /// by their tokens), those put back; the whole tree where it holds none, or where
    /// one left out is not there to put back.
    private func drawn(name: String, state: JSON, over held: PaneTree?) async throws -> PaneTree {
        var tree: PaneTree?
        if let held, let known = held.tokens {
            tree = try await transport.panes(name: name, state: state, known: known).reusing(held)
        }
        let made: PaneTree
        if let tree { made = tree } else { made = try await transport.panes(name: name, state: state) }
        if made.isTheDevices, hasGraph, let own = try? await fromCopy(name, state, whole: false) { return own.tree }
        return made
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
        if tree?.isTheDevices == true, hasGraph { return await tested(fromCopy: objects, drawing: mine) }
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
    /// asked: where its answer differs it is offered, not drawn over it) -> the tree, or nil.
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
        let drawn: (tree: PaneTree, graph: CoreRoom)?
        do { drawn = hasGraph ? try await fromCopy(name, state, whole: false) : nil } catch {
            if mine == generation { notice = "Couldn't draw this from the offline copy. \(plainly(error))" }
            return
        }
        guard mine == generation else { return }
        guard let (tree, graph) = drawn else {
            notice = "Couldn't show this. \(plainly(error))"
            return
        }
        let asked = await shown(name: name, tree, from: graph, scroll: scroll, arriving: arriving, drawing: mine)
        guard mine == generation else { return }
        logDrawn(name, state, fetch: nil, since: start)
        notice = offlineNotice(error)
        await tested(fromCopy: asked, drawing: mine)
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
        name: String, _ tree: PaneTree, from graph: CoreRoom? = nil, offline: Bool? = nil, scroll: ScreenScrollState,
        arriving: Bool = false, fresh: Bool = false, drawing mine: Int
    ) async -> [String] {
        let asked = unanswered(tree)
        var nextTested: JSON = [:]
        // (what was said of its commands is not kept: that was of another state, and
        // this tree came with the answer for its own)
        if !asked.isEmpty, case .document(let before) = displayed, before.name == name { nextTested = before.tested }
        var document = DisplayedScreen.Document(
            name: name, state: tree.state, tree: tree, offline: offline ?? (graph != nil), tested: nextTested, scroll: scroll)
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
