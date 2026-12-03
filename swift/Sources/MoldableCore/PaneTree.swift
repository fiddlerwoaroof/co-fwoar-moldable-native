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

    public init(_ json: JSON) {
        title = json["title"]?.string ?? "Untitled UI"
        root = json["root"]
        state = json["state"] ?? [:]
        table = json["table"] ?? [:]
        problems = json["problems"]?.array ?? []
        regions = (json["regions"]?.array ?? []).compactMap(\.string)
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
