import MoldableCore
import SwiftUI

// The designer's bar, as both ports draw it: the commands of the table in force that take a
// place in a toolbar, each presented in the view it names there — the Mac's window toolbar
// (DesignerWindow.swift), the navigation bar and the bottom toolbar on iOS
// (DesignerScreen.swift). Which commands, which apply and why one does not is the core's;
// this only says it as the platform's bar items.

extension Designer {
    /// The bar's items (co.fwoar.moldable.command-views): a toggle — one of the two states of
    /// a switch, Hide Properties and Show Properties — only where it applies, its twin
    /// standing in its place; the request to a model (design-ask's "design-ask") as the box,
    /// the model picker and Ask (facts#f8d3f2e8); every other a button, disabled where it
    /// does not apply, saying why (facts#80164612). `placement` says where each goes.
    func barItems(placement: (TableCommand) -> BarItem.Placement = { _ in .primary }) -> [BarItem] {
        session.toolbarCommands.compactMap { command in
            let enabled = enabled(command.name)
            if command.isToggle, !enabled { return nil }
            if command.toolbarView == "design-ask" {
                var item = askItem(command)
                item.placement = placement(command)
                return item
            }
            return .button(
                id: command.name, title: command.title, systemImage: command.symbol ?? "circle",
                help: enabled ? nil : whyNot(command.name), placement: placement(command), enabled: enabled
            ) { [weak self] in Task { await self?.run([.string(command.name)]) } }
        }
    }

    /// What would make a command apply: the operation the session lacks, else its hint.
    func whyNot(_ name: String) -> String? {
        session.withheld(name) ?? session.commandTable?["commands"]?[name]?["hint"]?.string
    }

    /// The request to a model as the designer says it may be made (its "ask"): the models
    /// offered, the one chosen where nothing else is, and — sent — the command run with
    /// what was typed and the model chosen. No model is asked that was not shown.
    var asking: BarAsk? {
        guard let command = session.toolbarCommands.first(where: { $0.toolbarView == "design-ask" }) else { return nil }
        return askSpec(command)
    }

    private func askSpec(_ command: TableCommand) -> BarAsk {
        let ask = shown["ask"] ?? [:]
        let models = (ask["models"]?.array ?? []).compactMap { m -> BarAsk.Model? in
            guard let id = m["id"]?.string else { return nil }
            return BarAsk.Model(id: id, label: m["label"]?.string ?? id)
        }
        let can = ask["can"]?.bool == true && !models.isEmpty
        let chosen = ask["default"]?.string.flatMap { id in models.contains { $0.id == id } ? id : nil } ?? models.first?.id
        return BarAsk(
            placeholder: "Ask for a change (about the selected component)",
            models: models,
            chosen: chosen,
            sending: ask["asking"]?.bool == true,
            refusal: can ? nil : "This session may not ask a model (the 'ask' operation), or the server offers none."
        ) { [weak self] request, model in
            Task { await self?.run([.string(command.name), .string(request), .string(model)]) }
        }
    }

    private func askItem(_ command: TableCommand) -> BarItem {
        let spec = askSpec(command)
        return BarItem(
            id: command.name, title: command.title, systemImage: command.symbol ?? "sparkles",
            help: spec.refusal, enabled: spec.refusal == nil, role: .ask(spec)
        )
    }
}

// MARK: - The outline as a list

/// A row of the designer's outline gadget, flattened as a list draws it where it has no
/// outline of its own to give the rows to (iOS): its depth, and where it is among its
/// parent's children, so a drop on it can be said as the place the core names.
struct DesignerOutlineRow: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let depth: Int
    /// The parent's id, nil for the root; and where among the parent's children it is.
    let parent: String?
    let position: Int
    let drag: JSON?
    let activate: JSON?
    let hasChildren: Bool

    /// The gadget's rows, nested, as one list: each before its children.
    static func rows(_ gadget: JSON) -> [DesignerOutlineRow] {
        var out: [DesignerOutlineRow] = []
        func walk(_ rows: [JSON], depth: Int, parent: String?) {
            for (i, row) in rows.enumerated() {
                let id = row["id"]?.string ?? ""
                let children = row["children"]?.array ?? []
                out.append(
                    DesignerOutlineRow(
                        id: id, title: row["title"]?.string ?? "", detail: row["detail"]?.string ?? "",
                        symbol: row["symbol"]?.string ?? "square.dashed", depth: depth, parent: parent, position: i,
                        drag: row["drag"].flatMap { $0.isNull ? nil : $0 }, activate: row["activate"]?.array.map(JSON.array),
                        hasChildren: !children.isEmpty))
                walk(children, depth: depth + 1, parent: id)
            }
        }
        walk(gadget["rows"]?.array ?? [], depth: 0, parent: nil)
        return out
    }

    /// Where what is held goes, let go on this row, among the gadget's "drops": near its top
    /// edge before it, among its parent's children; else into it, where the core says it
    /// takes it so — each the other where it is no place — or nil, where neither is.
    func place(among drops: [JSON], nearTop: Bool) -> JSON? {
        let into = drops.first { $0["parent"]?.string == id && ($0["index"]?.isNull ?? true) }
        let before = parent.flatMap { parent in
            drops.first { $0["parent"]?.string == parent && $0["index"]?.number == Double(position) }
        }
        return nearTop ? before ?? into : into ?? before
    }
}
