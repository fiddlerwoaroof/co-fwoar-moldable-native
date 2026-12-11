import Foundation

// MARK: - More of the framework's own effects

extension Session {
    /// An effect of the framework's own beyond those `perform` does itself — a link
    /// copied, and those that ask the server: an object described or explored, the graph
    /// edited — done as the browser's command loop does it -> whether it drew a tree;
    /// nil where `what` is none of them, or lacks what it needs (it is then said, not done).
    func frameworkEffect(_ what: String, _ args: [BoundArg]) async -> Bool? {
        switch what {
        case "copy-link":
            // the address shown, at that place on the page
            if let id = args.first?.text {
                let page = (address ?? "").split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
                Self.copy(page + "#" + id)
                notice = "link copied"
                return false
            }
        case "describe":
            if let arg = args.first, await describe(arg) { return false }
        case "palette":
            // every command by name: the port shows the list (`paletteOpen`)
            openPalette()
            return false
        case "moldable/explore":
            // where the application explores an object, by its route table
            if let object = args.first?.text, !object.isEmpty, frame != nil {
                return await follow(exploreAddress(object))
            }
        case "schema-set", "schema-remove", "schema-declare", "fact-assert", "fact-retract":
            return await edit(what, args)
        default:
            break
        }
        return nil
    }

    /// An object described: the UI `describe` drawn for it (by the server, else from the
    /// copy), kept for the port to show over what is shown — nothing of what is shown is
    /// drawn again, and the address stays. -> whether there was something to describe.
    fileprivate func describe(_ arg: BoundArg) async -> Bool {
        // an entity by its ref, else by its id (one the graph has no name for)
        let eid = arg.presentation?["eid"]?.number.map { JSON.number($0).text }
        let object = arg.text.isEmpty ? eid ?? "" : arg.text
        guard !object.isEmpty else { return false }
        do {
            let tree = try await panes("describe", state: ["object": .string(object)])
            if tree.root != nil {
                described = DescribedObject(object: object, title: arg.title ?? object, tree: tree)
                notice = nil
            } else {
                notice = "Couldn't describe \(object)."
            }
        } catch {
            notice = "Couldn't describe \(object). \(plainly(error))"
        }
        return true
    }

    /// The graph edited (the `:schema` and `:facts` components' effects): the server
    /// writes the change, as the browser asks it to, and what is shown is drawn again
    /// over the graph as it now is -> whether it was (a tree was drawn).
    fileprivate func edit(_ effect: String, _ args: [BoundArg]) async -> Bool {
        func text(_ at: Int) -> String { args.indices.contains(at) ? args[at].text : "" }
        // a form's fields, as its button sends them: JSON text ({field value})
        func form(_ at: Int) -> JSON { (try? JSON.parse(text(at).isEmpty ? "{}" : text(at))) ?? [:] }
        let schema = effect.hasPrefix("schema-")
        let body: JSON
        switch effect {
        case "schema-set": body = ["set": form(0)]
        case "schema-remove": body = ["remove": .string(text(0))]
        case "schema-declare": body = ["declare": form(0)]
        case "fact-assert":
            var fact = form(1).object ?? [:]
            fact["ref"] = .string(text(0))
            body = ["assert": .object(fact)]
        default:
            body = ["retract": ["ref": .string(text(0)), "attr": .string(text(1)), "json": .string(text(2))]]
        }
        do {
            _ = try await transport.write(schema ? "/api/schema" : "/api/facts", body)
        } catch {
            notice = "not done: \(plainly(error))"
            return false
        }
        await redraw()
        return true
    }
}
