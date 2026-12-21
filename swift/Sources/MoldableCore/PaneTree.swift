import Foundation

/// A UI document as data (co.fwoar.moldable.ui/panes): its title, the root pane,
/// the state it was made in, the command table its gestures run on, its problems
/// and the names of its regions. In CLIM's terms, the frame's panes, still abstract:
/// which concrete view draws each one is the port's frame manager's to decide.
public struct PaneTree: Hashable, Sendable {
    public var title: String
    public var root: JSON?
    public var state: JSON
    public var table: JSON
    public var problems: [JSON]
    public var regions: [String]
    /// The document's EDN text, as the server sends it with the tree: what is kept
    /// to draw it again offline, and what its tested translators are asked of.
    public var source: String?
    /// What else came with the tree, by key: what an application asked to come with
    /// each tree (`HTTPTransport.panesQuery`), such as the wiki's pages' texts.
    public var extras: [String: JSON]

    static let ownKeys: Set<String> = ["name", "title", "root", "state", "table", "problems", "regions", "source"]

    public init(_ json: JSON) {
        title = json["title"]?.string ?? "Untitled UI"
        root = json["root"]
        state = json["state"] ?? [:]
        table = json["table"] ?? [:]
        problems = json["problems"]?.array ?? []
        regions = (json["regions"]?.array ?? []).compactMap(\.string)
        source = json["source"]?.string
        extras = (json.object ?? [:]).filter { !PaneTree.ownKeys.contains($0.key) }
    }

    /// The tree as the server sends one: what `init` reads, to be kept and read again.
    public var json: JSON {
        var o = extras
        o["title"] = .string(title)
        if let root { o["root"] = root }
        o["state"] = state
        o["table"] = table
        o["problems"] = .array(problems)
        o["regions"] = .array(regions.map(JSON.string))
        if let source { o["source"] = .string(source) }
        return .object(o)
    }

    /// Which of its commands that say `:when` apply in the state it was drawn in
    /// ({name true}; co.fwoar.moldable.ui/enabled-commands): what came with the tree
    /// as "tested", answered by whoever drew it — the server, or the core.
    public var enabledCommands: JSON { extras["tested"]?["commands"] ?? [:] }

    /// Every object a presentation in the tree stands for, as the server is asked
    /// about it (a ref; a plain value with its mark), once each, in order.
    public var objects: [String] {
        var seen = Set<String>(), out: [String] = []
        func walk(_ x: JSON) {
            switch x {
            case .object(let o):
                if x.isPresentation, let object = o["object"]?.string {
                    let key = o["value"]?.bool == true ? "=" + object : object
                    if seen.insert(key).inserted { out.append(key) }
                }
                o.keys.sorted().forEach { k in if k != "table" { walk(o[k]!) } }
            case .array(let a): a.forEach(walk)
            default: break
            }
        }
        if let root { walk(root) }
        return out
    }

    /// A behaviour pane (`:kind :behaviour`) in the tree by tag -> the first matching pane,
    /// or nil where the document did not ask for that behaviour.
    public func behaviour(_ tag: String) -> JSON? {
        func walk(_ pane: JSON) -> JSON? {
            if pane.kind == "behaviour", pane.tag == tag { return pane }
            return pane.children.lazy.compactMap(walk).first
        }
        return root.flatMap(walk)
    }

    /// Resolve a pane's prop against this tree's `state` (`["state", slot]` -> `state[slot]`,
    /// or a literal prop value as written).
    public func resolvedProp(_ name: String, in pane: JSON) -> JSON? {
        let prop = pane.props[name]
        if let arr = prop?.array, arr.count == 2, arr[0].string == "state", let slot = arr[1].string {
            return state[slot]
        }
        return prop
    }
}

// MARK: - Panes kept: a tree drawn again is sent without the panes still held

public extension PaneTree {
    /// Under these keys of a pane there is no pane: what it was written with, a text's
    /// tree (as the server's walk has it: `co.fwoar.moldable.ui/panes`).
    internal static let neverPanes: Set<String> = ["props", "doc", "table", "html"]

    /// Every pane of the tree that says its token (a tree asked for with them), by its
    /// uid: what a redraw tells the server it holds ({uid token}).
    var held: [String: JSON] {
        var out: [String: JSON] = [:]
        func walk(_ x: JSON) {
            switch x {
            case .object(let o):
                if let uid = o["uid"]?.string, o["token"]?.string != nil { out[uid] = x }
                for (k, v) in o where !PaneTree.neverPanes.contains(k) { walk(v) }
            case .array(let a): a.forEach(walk)
            default: break
            }
        }
        if let root { walk(root) }
        return out
    }

    /// The tokens of the panes held ({uid token}), as the server is told them; nil for a
    /// tree whose panes say none (the core's own, a server that gives none).
    var tokens: JSON? {
        let held = held
        guard !held.isEmpty else { return nil }
        return .object(held.compactMapValues { $0["token"] })
    }

    /// This tree with every pane the server left out (`{"uid" "token" "reuse": true}`:
    /// one it was told is held) put back from `previous`, the tree that held it -> nil
    /// where one is not there to put back (the whole tree is then asked for).
    func reusing(_ previous: PaneTree?) -> PaneTree? {
        guard let root else { return self }
        let held = previous?.held ?? [:]
        var missing = false
        func put(_ x: JSON) -> JSON {
            switch x {
            case .object(let o):
                if o["reuse"]?.bool == true, let uid = o["uid"]?.string {
                    if let kept = held[uid], kept["token"] == o["token"] { return kept }
                    missing = true
                    return x
                }
                var out = o
                for (k, v) in o where !PaneTree.neverPanes.contains(k) {
                    switch v {
                    case .object, .array: out[k] = put(v)
                    default: break
                    }
                }
                return .object(out)
            case .array(let a): return .array(a.map(put))
            default: return x
            }
        }
        var out = self
        out.root = put(root)
        return missing ? nil : out
    }
}

public extension PaneTree {
    /// This tree as a frame with `content`'s regions placed, as the browser places them:
    /// each region in the frame's empty `place` whose name is the region's,
    /// marked `"placed"`. A region with no such place follows the frame's content. A
    /// content tree with no regions is placed whole in the element `otherwise` names,
    /// if there is one. -> the frame's root, or nil where the frame has none.
    func placing(_ content: PaneTree?, otherwise: String? = nil) -> JSON? {
        guard let root else { return nil }
        guard let content, let top = content.root else { return root }
        var regions: [String: JSON] = [:], order: [String] = []
        func collect(_ pane: JSON) {
            if pane.tag == "region", let name = pane.props["name"]?.string {
                if regions[name] == nil { order.append(name) }
                regions[name] = pane
            } else {
                pane.children.forEach(collect)
            }
        }
        collect(top)
        if regions.isEmpty, let otherwise {
            regions[otherwise] = top
            order = [otherwise]
        }
        var placed = Set<String>()
        func place(_ pane: JSON) -> JSON {
            guard case .object(var o) = pane else { return pane }
            if pane.tag == "place", let id = pane.props["name"]?.string, pane.children.isEmpty,
                let region = regions[id], !placed.contains(id)
            {
                placed.insert(id)
                o["children"] = .array([region])
                o["placed"] = .string(id)
                return .object(o)
            }
            if let children = o["children"]?.array { o["children"] = .array(children.map(place)) }
            return .object(o)
        }
        var framed = place(root)
        let rest = order.filter { !placed.contains($0) }.compactMap { regions[$0] }
        if !rest.isEmpty, case .object(var o) = framed {
            o["children"] = .array(framed.children + rest)
            framed = .object(o)
        }
        return framed
    }
}

/// What a pane says of itself (see co.fwoar.moldable.ui/panes): every pane has a
/// tag and a kind; a container its children; a component the port has no native
/// view for, the HTML the framework draws for it.
public extension JSON {
    var tag: String { self["tag"]?.string ?? "" }
    var kind: String { self["kind"]?.string ?? "" }
    var children: [JSON] { self["children"]?.array ?? [] }
    /// The HTML island: present exactly when the component has no `:pane`.
    var html: String? { self["html"]?.string }
    var props: JSON { self["props"] ?? [:] }

    /// A cell of a view's rows that stands for an object (an entity, or a plain
    /// value given a presentation type): it has an "object" and a "type".
    var isPresentation: Bool { self["object"]?.string != nil && self["type"]?.string != nil }

    /// What a presentation is called on the screen.
    var presentationTitle: String {
        self["title"]?.string ?? self["text"].map(\.text) ?? self["object"]?.string ?? text
    }
}

/// One UI a server offers (`GET /api/ui`).
public struct UIEntry: Hashable, Sendable, Identifiable {
    public var name: String
    public var title: String
    public var doc: String
    public var isInternal: Bool
    public var id: String { name }

    public init(name: String, title: String, doc: String = "", isInternal: Bool = false) {
        self.name = name
        self.title = title
        self.doc = doc
        self.isInternal = isInternal
    }
}
