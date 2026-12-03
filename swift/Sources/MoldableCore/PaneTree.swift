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

    public init(_ json: JSON) {
        title = json["title"]?.string ?? "Untitled UI"
        root = json["root"]
        state = json["state"] ?? [:]
        table = json["table"] ?? [:]
        problems = json["problems"]?.array ?? []
        regions = (json["regions"]?.array ?? []).compactMap(\.string)
        source = json["source"]?.string
    }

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
    public var id: String { name }

    public init(name: String, title: String, doc: String = "") {
        self.name = name
        self.title = title
        self.doc = doc
    }
}
