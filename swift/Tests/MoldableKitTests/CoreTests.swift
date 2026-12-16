import MoldableSwiftUI
import XCTest

@testable import MoldableCore

/// The fixtures (Fixtures/, written by co.fwoar.moldable-native.fixtures): what the
/// core is given, and each document's pane tree as the server made it.
enum Fixtures {
    static func json(_ name: String) throws -> JSON {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try JSON.parse(Data(contentsOf: url))
    }

    static var inputs: JSON { get throws { try json("inputs") } }
    static var trees: JSON { get throws { try json("trees") } }

    /// A core over the fixtures' graph and library.
    static func core() throws -> Core {
        let core = try Core()
        let inputs = try inputs
        try core.load(snapshot: try XCTUnwrap(inputs["snapshot"]).serialized)
        try core.setLibrary((inputs["library"]?.object ?? [:]).compactMapValues(\.string))
        return core
    }

    static func documents() throws -> [(name: String, source: String, state: JSON)] {
        (try inputs["documents"]?.array ?? []).compactMap { d in
            guard let name = d["name"]?.string, let source = d["source"]?.string else { return nil }
            return (name, source, d["state"] ?? [:])
        }
    }
}

final class CoreTests: XCTestCase {
    /// The conformance test, in JavaScriptCore itself: the trees the core makes on a
    /// device are the server's.
    func testTheCoreInJavaScriptCoreMakesTheServersPaneTrees() throws {
        let core = try Fixtures.core()
        let trees = try Fixtures.trees
        let docs = try Fixtures.documents()
        XCTAssertGreaterThanOrEqual(docs.count, 10)
        for doc in docs {
            let made = try JSON.parse(try core.panes(source: doc.source, state: doc.state).json.serialized)
            let want = try XCTUnwrap(trees[doc.name], doc.name)
            XCTAssertEqual(made, comparable(want), "\(doc.name): the core's tree differs from the server's")
        }
    }

    /// ticket:47c5e005 — a command says when it is enabled; the core says which are not,
    /// and does not run one.
    func testACommandThatIsNotEnabledIsNotRun() throws {
        let core = try Fixtures.core()
        guard case .object(var table)? = try Fixtures.trees["own"]?["table"],
            case .object(var commands)? = table["commands"], case .object(var pick)? = commands["pick"]
        else { return XCTFail("no table") }
        let grace: JSON = ["eid": 4, "type": "person", "title": "Grace Hopper", "object": "grace", "ns": "person"]
        XCTAssertFalse(try core.disabled(table: .object(table)).contains("pick"), "nothing said: nothing held back")
        // an operation the session's capability lacks
        pick["ops"] = ["edit"]
        commands["pick"] = .object(pick)
        table["commands"] = .object(commands)
        table["ops"] = ["read"]
        XCTAssertTrue(try core.disabled(table: .object(table)).contains("pick"))
        XCTAssertEqual(
            try core.run(table: .object(table), command: ["pick", "object"], given: ["object": grace], state: [:])["disabled"]?[
                "command"], "pick")
        XCTAssertNotEqual(try core.gesture(table: .object(table), on: grace, "select")?["command"], ["pick", "object"])
        table["ops"] = ["edit", "read"]
        XCTAssertFalse(try core.disabled(table: .object(table)).contains("pick"))
        // a :when, answered with the tree
        pick["tested"] = true
        commands["pick"] = .object(pick)
        table["commands"] = .object(commands)
        XCTAssertTrue(try core.disabled(table: .object(table)).contains("pick"))
        XCTAssertFalse(try core.disabled(table: .object(table), tested: ["commands": ["pick": true]]).contains("pick"))
        let out = try core.run(
            table: .object(table), command: ["pick", "object"], given: ["object": grace], state: ["who": "ada"],
            tested: ["commands": ["pick": true]])
        XCTAssertEqual(out["state"], ["who": "grace"])
    }

    func testAGadgetsCommandIsAnsweredForTheObjectItGives() throws {
        // (a :when about the object a command is given is answered per object: a gadget is
        // asked with the object it writes, as the browser's client/enablement! asks)
        let core = try Fixtures.core()
        guard case .object(var table)? = try Fixtures.trees["own"]?["table"],
            case .object(var commands)? = table["commands"], case .object(var pick)? = commands["pick"]
        else { return XCTFail("no table") }
        pick["tested"] = true
        pick["about"] = "who"
        commands["pick"] = .object(pick)
        table["commands"] = .object(commands)
        let tested: JSON = ["commands": ["pick": ["ada": true]]]
        XCTAssertTrue(try core.enabled(table: .object(table), tested: tested, command: ["pick", "ada"]))
        XCTAssertFalse(try core.enabled(table: .object(table), tested: tested, command: ["pick", "grace"]))
        XCTAssertTrue(try core.enabled(table: .object(table), tested: tested, command: ["pick"]), "the object not known yet: asked for")
        // a gadget writes its command: whether it may be used is asked of it
        let button = Gadget(["class": "push-button", "label": "Grace", "activate": ["pick", "grace"]])
        XCTAssertEqual(button.command, ["pick", "grace"])
        XCTAssertEqual(button.commandName, "pick")
        XCTAssertNil(Gadget(["class": "text-field"]).command)
    }

    func testTheCommandLoopRunsWhatTheBrowserRuns() throws {
        let core = try Fixtures.core()
        let table = try XCTUnwrap(try Fixtures.trees["own"]?["table"])
        let grace: JSON = ["eid": 4, "type": "person", "title": "Grace Hopper", "object": "grace", "ns": "person"]
        let hit = try XCTUnwrap(try core.gesture(table: table, on: grace, "select"))
        XCTAssertEqual(hit["command"], ["pick", "object"])
        let out = try core.run(table: table, command: hit["command"]!, given: ["object": grace], state: ["who": "ada"])
        XCTAssertEqual(out["state"], ["who": "grace"])
        XCTAssertEqual(out["changed"], true)
        // a value lacking: every argument asked for in a sheet; what it gave, the command again
        let asking = try core.run(table: table, command: ["set-slot", "word"], state: [:])["asking"]
        XCTAssertEqual(asking?["args"]?[1]?["arg"], "value")
        XCTAssertEqual(
            try core.accepted(table: table, command: ["set-slot", "word"], values: ["value": "lace"]),
            ["set-slot", "word", .value("lace")])
        XCTAssertNotNil(try core.acceptPanes(command: "note", supplied: [:])?["root"])
        XCTAssertNil(try core.acceptPanes(command: "pick", supplied: [:]))
        // no view accepts it, but its signature makes a sheet: a field for each argument,
        // an object's completing among the objects of its type and accepting nothing else
        let lacking: JSON = ["doc": "Pick", "args": [["arg": "who", "type": "person"], ["arg": "why", "type": "any"]]]
        XCTAssertEqual(Core.specs(of: lacking), [["who", "person"], ["why", "any"]])
        XCTAssertNil(Core.specs(of: nil))
        let made = try XCTUnwrap(try core.acceptPanes(command: "pick", supplied: ["why": .value("because")], asking: lacking))
        XCTAssertEqual(made["title"], "Pick")
        XCTAssertEqual(made["args"], ["who": "arg-0/value", "why": "arg-1/value"])
        let who = try XCTUnwrap(made["root"]?["children"]?[0]?["gadget"])
        XCTAssertEqual(who["strict"], true)
        XCTAssertFalse((who["options"]?.array ?? []).isEmpty, "the people there are")
        XCTAssertEqual(made["root"]?["children"]?[1]?["gadget"]?["value"], "because")
        XCTAssertNil(made["root"]?["children"]?[1]?["gadget"]?["options"])
        XCTAssertEqual(try core.menu(table: table, on: grace).first?["label"], "Show whom they know")
        // an argument of a type some view accepts (a place: a-place) is asked for by that
        // view, its instance named for the argument
        let going: JSON = ["doc": "Go", "args": [["arg": "from", "type": "place"], ["arg": "to", "type": "place"]]]
        let places = try XCTUnwrap(try core.acceptPanes(command: "", supplied: [:], asking: going))
        XCTAssertEqual(places["args"], ["from": "arg-0.chosen/value", "to": "arg-1.chosen/value"])
        XCTAssertEqual(places["root"]?["children"]?[1]?["gadget"]?["class"], "option-pane")
        // an object wanted says how to ask for it by name; what that sheet gives is the object
        let wanting = try XCTUnwrap(try core.run(table: table, command: ["pick"], state: [:])["wanting"])
        let naming = try XCTUnwrap(wanting["naming"])
        XCTAssertEqual(naming["args"], [["arg": "who", "type": "person"]])
        XCTAssertEqual(try core.named(naming: naming, values: ["who": " grace "]), ["object": "grace", "type": "person"])
        XCTAssertNil(try core.named(naming: naming, values: ["who": ""]))
    }

    /// A value that says its kind is asked for through the view that :edits that kind:
    /// the loop says the kind with what it lacks, and the sheet holds the view's gadget
    /// under the argument's own name.
    func testAValueThatSaysItsKindIsAskedForThroughTheViewThatEditsIt() throws {
        let core = try Fixtures.core()
        var library = (try Fixtures.inputs["library"]?.object ?? [:]).compactMapValues(\.string)
        library["prose-editor"] = """
            {:doc "prose, in a box of several lines" :edits "prose" :title "Prose"
             :props {:value {:type :string}}
             :value :edited
             :sources {:edited {:from :box :relation :value}}
             :layout [:field {:as :box :lines 4 :value [:prop :value]}]}
            """
        try core.setLibrary(library)
        let table: JSON = [
            "commands": [
                "jot": [
                    "doc": "Jot it", "args": [["title", "any"], ["text", "any", "prose"]], "sheet": true, "do": [["set", "word", "text"]],
                ]
            ]
        ]
        let command: JSON = ["jot", .value("a title"), .value("as it was")]
        let asking = try XCTUnwrap(try core.run(table: table, command: command, state: [:])["asking"])
        XCTAssertEqual(asking["args"]?[1]?["is"], "prose")
        XCTAssertEqual(Core.specs(of: asking), [["title", "any"], ["text", "any", "prose"]])
        // a value of the attribute another argument names says whose it is, not a kind
        let dependent: JSON = [
            "args": [["arg": "attribute", "type": "any"], ["arg": "to", "type": "any", "is": ["of": "attribute"]]]
        ]
        XCTAssertEqual(Core.specs(of: dependent), [["attribute", "any"], ["to", "any", ["of": "attribute"]]])
        let made = try XCTUnwrap(
            try core.acceptPanes(command: "jot", supplied: ["title": .value("a title"), "text": .value("as it was")], asking: asking))
        XCTAssertEqual(made["args"], ["title": "arg-0/value", "text": "arg-1/value"])
        let editor = try XCTUnwrap(made["root"]?["children"]?[1]?["children"]?[1]?["gadget"])
        XCTAssertEqual(editor["class"], "text-area")
        XCTAssertEqual(editor["live"], "arg-1/value")
        XCTAssertEqual(editor["value"], "as it was")
        // the view by itself
        let alone = try XCTUnwrap(try core.editPanes(kind: "prose", value: "said"))
        XCTAssertEqual(alone["title"], "Prose")
        XCTAssertEqual(alone["value"], "box/value")
        XCTAssertEqual(alone["root"]?["gadget"]?["value"], "said")
        XCTAssertNil(try core.editPanes(kind: "no-such"))
    }

    func testBoundArgAndSessionTransitionsAreTypedAndLossless() throws {
        let core = try Fixtures.core()
        XCTAssertEqual(BoundArg(json: .value("=x + 1")), .value("=x + 1"))
        XCTAssertEqual(BoundArg(json: .value("=x + 1"))?.text, "=x + 1")
        let person: JSON = ["object": "grace", "type": "person", "title": "Grace Hopper"]
        let bound = try XCTUnwrap(BoundArg(json: person))
        XCTAssertEqual(bound.objectRef, "grace")
        XCTAssertEqual(bound.title, "Grace Hopper")
        let code: JSON = ["object": "(+ 1 2)", "type": "code-block", "value": true]
        XCTAssertNil(BoundArg(json: code)?.objectRef, "a value presentation is not an entity ref")
        XCTAssertEqual(BoundArg(json: code)?.text, "(+ 1 2)")

        XCTAssertEqual(try core.stateQuery(["word": "=lace", "who": .null, "path": "ada|london"]), "path=ada%7Clondon&word=%3Dlace")
        let parsed = try XCTUnwrap(try core.parseAddress("/ui/browse?entity=x#ann%3Ay"))
        XCTAssertEqual(parsed["path"], "/ui/browse")
        XCTAssertEqual(parsed["query"], ["entity": "x"])
        XCTAssertEqual(parsed["fragment"], "ann:y")
    }

    func testJSONReadsAndWritesItself() throws {
        let v = try JSON.parse(#"{"a":[1,2.5,"x",true,null],"b":{"c":"d/e"}}"#)
        XCTAssertEqual(v["a"]?[1]?.number, 2.5)
        XCTAssertEqual(v["a"]?[0]?.text, "1")
        XCTAssertEqual(v.serialized, #"{"a":[1,2.5,"x",true,null],"b":{"c":"d/e"}}"#)
        XCTAssertEqual(try JSON.parse(v.serialized), v)
    }
}

/// The same value, read as the core's JSON is read (numbers as doubles).
func comparable(_ v: JSON) -> JSON { (try? JSON.parse(v.serialized)) ?? v }

extension PaneTree {
    /// The tree as the JSON it was read from (what the fixtures hold).
    var json: JSON {
        var o: [String: JSON] = [
            "title": .string(title), "state": state, "table": table,
            "problems": .array(problems), "regions": .array(regions.map(JSON.string)),
        ]
        if let root { o["root"] = root }
        // (which of its commands that say :when apply: it came with the tree)
        if let tested = extras["tested"] { o["tested"] = tested }
        return .object(o)
    }
}
