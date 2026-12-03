import Foundation
import Observation

/// One window's moldable UI: which UI is shown, the state it is in, its pane tree,
/// and the one command loop every gesture and gadget goes through. A port's views
/// observe it and call `gesture` and `run`; nothing else changes the state.
///
/// The loop is the core's (co.fwoar.moldable-native.loop): it says what a gesture
/// runs and what a command does to the state; the session applies the state, asks
/// the transport for the tree again when the state changed, and does the effects
/// left for the host — showing another UI here; the rest are said, not done yet.
@MainActor
@Observable
public final class Session {
    public let transport: Transport
    private let core: Core

    public private(set) var uis: [UIEntry] = []
    public private(set) var name: String?
    public private(set) var tree: PaneTree?
    public private(set) var state: JSON = [:]
    /// What the session could not do, said to the person (an effect this port does
    /// not do yet, an argument it cannot ask for yet, a server's refusal).
    public private(set) var notice: String?
    /// Whether a tree is being fetched.
    public private(set) var loading = false
    /// The translators that ask the graph, answered for the objects shown ({id
    /// {object answer}}). Empty for now: those translators do not apply here yet.
    public var tested: JSON = [:]

    public init(transport: Transport, core: Core) {
        self.transport = transport
        self.core = core
    }

    public func refreshListing() async {
        do { uis = try await transport.listing() } catch { notice = "could not list the UIs: \(error)" }
    }

    /// Show a UI, in its initial state (or `state` over it).
    public func show(_ name: String, state: JSON = [:]) async {
        self.name = name
        self.state = state
        notice = nil
        await redraw()
    }

    /// Ask for the tree again, in the state the session holds.
    public func redraw() async {
        guard let name else { return }
        loading = true
        defer { loading = false }
        do {
            let tree = try await transport.panes(name: name, state: state)
            self.tree = tree
            state = tree.state
        } catch {
            notice = "could not draw \(name): \(error)"
        }
    }

    /// What a gesture on a presentation would run, in words (the pointer's line).
    public func pointerDoc(_ gesture: String, on presentation: JSON) -> String? {
        guard let table = tree?.table else { return nil }
        return (try? core.gesture(table: table, tested: tested, on: presentation, gesture))??["doc"]?.string
    }

    /// The menu a presentation raises (a right click, a long press).
    public func menu(for presentation: JSON) -> [JSON] {
        guard let table = tree?.table else { return [] }
        return (try? core.menu(table: table, tested: tested, on: presentation)) ?? []
    }

    /// A gesture on a presentation: run what the best translator for it offers.
    public func gesture(_ gesture: String, on presentation: JSON, given extra: [String: JSON] = [:]) async {
        guard let table = tree?.table else { return }
        do {
            guard let hit = try core.gesture(table: table, tested: tested, on: presentation, gesture),
                  let command = hit["command"] else { return }
            await run(command, given: extra.merging(["object": presentation]) { a, _ in a })
        } catch {
            notice = "\(error)"
        }
    }

    /// Run a command `[name arg ...]`; an argument naming a key of `given` is what
    /// it holds (a translator's "object": the presentation it fired on).
    public func run(_ command: JSON, given: [String: JSON] = [:]) async {
        guard let table = tree?.table else { return }
        do {
            let out = try core.run(table: table, command: command, given: .object(given), state: state)
            if let wanting = out["wanting"] {
                // a sheet, or pointing, asks for it: to come in this port
                notice = "\(wanting["doc"]?.string ?? "this") needs \(wanting["arg"]?.string ?? "an argument") (\(wanting["type"]?.string ?? "")): not asked for here yet"
                return
            }
            if let unknown = out["unknown"]?.string {
                notice = "no command \(unknown)"
                return
            }
            if let next = out["state"] { state = next }
            notice = nil
            var shown = false
            for effect in out["effects"]?.array ?? [] {
                shown = await perform(effect) || shown
            }
            if out["changed"]?.bool == true && !shown { await redraw() }
        } catch {
            notice = "\(error)"
        }
    }

    /// An effect the core left for the host -> whether it drew a tree.
    private func perform(_ effect: JSON) async -> Bool {
        let parts = effect.array ?? []
        let what = parts.first?.string ?? ""
        let arg: JSON? = parts.count > 1 ? parts[1] : nil
        switch what {
        case "show-ui":
            if let name = arg?.text, !name.isEmpty {
                await show(name.hasPrefix("=") ? String(name.dropFirst()) : name)
                return true
            }
        case "inspect":
            if let object = arg?["object"]?.string, uis.contains(where: { $0.name == "inspect" }) || uis.isEmpty {
                await show("inspect", state: ["path": .string(object)])
                return true
            }
        default:
            break
        }
        notice = "not done here yet: \(what)\(arg.map { " " + ($0["title"]?.string ?? $0["object"]?.string ?? $0.text) } ?? "")"
        return false
    }
}
