import Foundation

// MARK: - More of the framework's own effects

extension Session {
    /// An effect of the framework's own beyond those `perform` does itself — a link
    /// copied, and those that ask the server: an object described or explored, the graph
    /// edited — done as the browser's command loop does it -> whether it drew a tree;
    /// nil where `what` is none of them, or lacks what it needs (it is then said, not done).
    func frameworkEffect(_ what: String, _ args: [BoundArg]) async -> Bool? {
        switch what {
        case "reload":
            // what is shown, as it now is (facts#8d71877c)
            return await reload()
        case "scroll":
            // the main part of the window's scroll, moved by its view (`mainScroll`)
            if let target = args.first?.text, !target.isEmpty {
                scrollAsked = target
                scrollings += 1
                return false
            }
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
            await openPalette()
            return false
        case "accept-name":
            // while an object is pointed at: it is named in a sheet instead
            await nameWanted()
            return false
        case "accept-cancel":
            // … or the command is given up
            cancelWanted()
            return false
        case "accept-default":
            // … or the one offered — the last pointed at that fits — is taken
            await takeOffered()
            return false
        case "moldable/explore":
            // where the application explores an object, by its route table
            if let object = args.first?.text, !object.isEmpty, frame != nil {
                return await follow(exploreAddress(object))
            }
        case "schema-set", "schema-remove", "schema-declare", "fact-assert", "fact-retract":
            return await edit(what, args)
        case "import-data":
            return await importData(args)
        case "design":
            // molding in place: the designer is the server's, shown by the port over
            // what is shown (`molding`); nothing here is drawn again until it closes
            // (a view there is, or a new one: the address is the core's to say)
            if args.count >= 3, !args[0].text.isEmpty {
                if offline {
                    notice = "The designer is the server's: it can't be opened offline."
                } else {
                    molding = MoldedView(view: args[0].text, object: args[1].text, address: args[2].text)
                    notice = nil
                }
                return false
            }
        case "design-ui":
            // the designer on a UI by its name: the server's too, shown the same way.
            // (What a name may be is the server's to say, in the designer it shows.)
            if let name = args.first?.text.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                if offline {
                    notice = "The designer is the server's: it can't be opened offline."
                } else {
                    molding = MoldedView(document: name)
                    notice = nil
                }
                return false
            }
        case "design-shown":
            // … on the UI shown
            if let name, !name.isEmpty {
                return await frameworkEffect("design-ui", [.value(name)])
            }
            notice = "There is no view here to design."
            return false
        case "ask-for-ui":
            // a UI drafted by a model from a request: the browser's designer names the
            // new UI and shows the models first; no port does that yet
            notice = "Asking for a UI is done in the browser's designer: not here yet."
            return false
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
        await wroteShown()
        return true
    }

    /// One attribute of an object changed from the value it holds to another (the
    /// `change` command, a view's one write): posted as the browser's command loop posts
    /// it — `POST /api/change`, the object named by the `Moldable-Scope` header, to
    /// which the server narrows the transport's token; the body names no entity — and
    /// what is shown drawn again over the graph as it now is. A refusal (the object no
    /// longer holds the old value; an attribute no view may change) is said, and nothing
    /// is drawn again -> whether it was.
    func change(_ parts: [JSON]) async -> Bool {
        guard parts.count >= 4, let scope = BoundArg(json: parts[0])?.text, !scope.isEmpty else {
            notice = "not changed: a change names its object, attribute, old and new values"
            return false
        }
        // a value as the browser's loop reads one: a value's text, an object's ref, a
        // literal ("=" its mark of a value) — and nothing as nothing
        func value(_ x: JSON) -> JSON {
            if let v = x["value"]?.string { return .string(v) }
            if let o = x["object"] { return o }
            if let s = x.string, s.hasPrefix("=") { return .string(String(s.dropFirst())) }
            return x
        }
        var fields: [String: JSON] = ["attr": .string(value(parts[1]).text), "old": value(parts[2]), "new": value(parts[3])]
        // a move that asks for a value (the `move` command): the attribute it asks for,
        // and the value, set with it
        if parts.count >= 6 {
            let asks = value(parts[4]).text
            if !asks.isEmpty { fields["with"] = .object([asks: value(parts[5])]) }
        }
        let body = JSON.object(fields)
        do {
            _ = try await transport.write("/api/change", body, headers: ["Moldable-Scope": scope])
        } catch {
            notice = "not changed: \(plainly(error))"
            return false
        }
        notice = nil
        // (the reader's own write: what its rebuild brings is drawn, not noted)
        await wroteShown()
        return true
    }

    /// The designer was closed: the components as they now are given to the core that draws
    /// (and kept, where a copy is), and what is shown drawn again — in the state it was in,
    /// at the address it had — so the view just molded is the one seen.
    public func molded() async {
        guard molding != nil else { return }
        molding = nil
        await moldedBeside()
    }

    /// What is to be molded, taken: the port shows it beside what is shown — in a window of
    /// its own — and says when it was saved (`moldedBeside`).
    public func takeMolding() -> MoldedView? {
        defer { molding = nil }
        return molding
    }

    /// A UI or a view was saved by a designer beside this session: the components as they
    /// now are taken up, and what is shown drawn again.
    public func moldedBeside() async {
        if hasGraph, let library = try? await transport.library() {
            await take(library: library)
        }
        // (a UI may have been made: the list of them is asked for again)
        await refreshListing()
        await redraw()
    }

    /// What this connection may do is asked of the server again (it can be given more, or less,
    /// while the app is open: what is shown says what it was when that was drawn). Where it
    /// has changed, the frame and what is shown are drawn again by what it is now.
    public func renewOperations() async {
        guard frameTree != nil || tree != nil,
            let now = try? await transport.read("/api/session", [])["ops"]?.array
        else { return }
        func isStale(_ drawn: PaneTree?) -> Bool {
            guard let held = drawn?.table["ops"]?.array else { return false }
            return Set(held) != Set(now)
        }
        if isStale(frameTree), let frameName { await loadFrame(frameName) }
        if isStale(tree) { await redraw() }
    }

    /// A file's rows imported as they were mapped (the `:import` component's button):
    /// the server does it, as the browser asks it to (`POST /api/import {file, form}`),
    /// and what it says is put in the slot `imported` — the UI is then drawn again, over
    /// the graph as it now is -> whether it was.
    fileprivate func importData(_ args: [BoundArg]) async -> Bool {
        func text(_ at: Int) -> String { args.indices.contains(at) ? args[at].text : "" }
        let form = (try? JSON.parse(text(1).isEmpty ? "{}" : text(1))) ?? [:]
        let said: String
        var imported = false
        do {
            let out = try await transport.write("/api/import", ["file": .string(text(0)), "form": form])
            imported = true
            let count = out["count"]?.number.map { Int($0) } ?? 0
            said = "\(count) object\(count == 1 ? "" : "s") of type \(out["type"]?.text ?? "") from \(out["file"]?.text ?? text(0))"
        } catch {
            said = "not imported: \(plainly(error))"
        }
        guard case .document(var d) = displayed, var state = d.state.object else {
            notice = said
            return false
        }
        state["imported"] = .string("=" + said)
        d.state = .object(state)
        displayed = .document(d)
        if imported { await wroteShown() } else { await redraw() }
        // a document with no such slot has nowhere to show it: it is said
        if self.state["imported"]?.string != "=" + said { notice = said }
        return true
    }

    /// A file given to the server to keep (a `file-chooser` gadget: the browser's
    /// `data-file-command`, `POST /api/import-file?name=…` with the file's bytes), and
    /// the gadget's command run with the name it was kept under last, a plain value.
    public func keep(fileAt url: URL, then command: JSON) async {
        // a file outside the app's own is readable only while its scope is held
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let bytes = try? Data(contentsOf: url) else {
            notice = "Couldn't read \(url.lastPathComponent)."
            return
        }
        await keep(file: url.lastPathComponent, bytes: bytes, then: command)
    }

    /// The same, of bytes at hand.
    public func keep(file name: String, bytes: Data, then command: JSON) async {
        do {
            let out = try await transport.upload("/api/import-file", [URLQueryItem(name: "name", value: name)], bytes)
            guard let kept = out["file"]?.string, let base = command.array else {
                notice = "not kept: the server did not say where"
                return
            }
            await run(.array(base + [.value(kept)]))
        } catch {
            notice = "not kept: \(plainly(error))"
        }
    }
}
