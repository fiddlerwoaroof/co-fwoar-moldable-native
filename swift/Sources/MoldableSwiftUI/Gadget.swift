import MoldableCore
import SwiftUI

/// A gadget, after CLIM: the framework says what it is — its class and its callbacks,
/// each a command (`co.fwoar.moldable.ui/gadget`) — and this port draws each class
/// once, with its own control. A callback runs through the one command loop, as the
/// browser's `data-command` and `data-value-command` do:
///
/// | class | control | callback |
/// |---|---|---|
/// | `push-button` | a button | `activate`, as it is |
/// | `text-field`, `text-area` | a field (Return), an editor (Set) | `value-changed`, the text last |
/// | `option-pane` | a menu | `value-changed`, the option's value last |
/// | `toggle-button` | a switch (a check box on the Mac) | — (a form's field) |
/// | `grid` | rows of fields, a button to add one and one to take each out | — (it holds its rows, as written) |
/// | `file-chooser` | a button that opens the platform's file picker | `file`, the name the server kept the file under last |
/// | `files` | a button that opens the picker for several, and what is held | — (it holds the files, `Session.hold`, and their names) |
///
/// A gadget that holds its value under a live name an `:edit` pane says it edits
/// (`EditPane`) gives it to that pane's command: a choice as it is made, a field's text
/// on Return, and anything by the pane's own button (`Session.commit(live:)`).
///
/// A text is marked a plain value ("=…") where the gadget says `plain`; an option's
/// value carries its own mark. No pane names a command but through its gadget.
///
/// A gadget that says `live` has no callback: what it holds is kept by the session
/// under that name (`Session.setLive`, a live source of one row) and read when the sheet it is in is accepted —
/// the fields and menus of a view that :accepts a command, and a form's fields. A
/// push-button that says `accept` is a view's own for the command it accepts: its
/// command with each argument it lacks read under the live name the view holds it by
/// (else the "value" the read says it was drawn with). A
/// push-button that says `form` sends a form (as the browser's data-form-command): its
/// command with `{field value}` last, as JSON, a plain value — each field's value what
/// the session holds under its live name, else what it was drawn with.
public struct Gadget {
    public let spec: JSON
    public init(_ spec: JSON) { self.spec = spec }

    public var kind: String { spec["class"]?.string ?? "" }
    public var label: String? { spec["label"]?.string }
    public var isCode: Bool { spec["code"]?.bool == true }

    /// The command its activation runs (a push-button's).
    public var activation: JSON? { spec["activate"] }

    /// The name of the command it issues — its activation's, else its new value's —
    /// or nil where it issues none (it holds its value for a sheet): a gadget whose
    /// command is not enabled is drawn disabled (`Session.enabled`).
    public var commandName: String? { command?.array?.first?.string }

    /// The command it issues as it writes it ([name, arg …]): its activation, else its new
    /// value's, else its files' — what whether it may be used is asked of
    /// (`PaneContext.enabled`), with the object it gives the command.
    public var command: JSON? { spec.gadgetCommand }

    /// The command a push-button that sends a form runs: its activation with the
    /// fields' values last, read through `held` (a field's live name -> what the
    /// session holds); nil where it sends no form.
    public func sending(_ held: (String) -> String?) -> JSON? {
        // a button of a view that accepts its command where it stands: each argument the
        // command lacks read where the view holds it, in the command's order (one the
        // view does not hold, and those after it, are asked for as any is)
        if let reads = spec["accept"]?.array, let base = activation?.array {
            var args = base
            for read in reads {
                guard let live = read["live"]?.string else { break }
                // (what was not typed is given as the view was drawn with it)
                args.append(.value(held(live) ?? read["value"]?.string ?? ""))
            }
            return .array(args)
        }
        if let live = spec["submit"]?.string, let base = activation?.array {
            let text = held(live) ?? spec["value"]?.string ?? ""
            return .array(base + [.value(text)])
        }
        guard let base = activation?.array, let fields = spec["form"]?.array else { return nil }
        var values: [String: JSON] = [:]
        for f in fields {
            guard let name = f["field"]?.string else { continue }
            let given = f["live"]?.string.flatMap(held)
            if f["toggle"]?.bool == true {
                values[name] = .bool(given.map { $0 == "true" } ?? (f["value"]?.bool ?? false))
            } else {
                values[name] = .string(given ?? f["value"]?.text ?? "")
            }
        }
        return .array(base + [.value(JSON.object(values).serialized)])
    }

    /// Whether it is a view's own button for the command the view accepts (`accept`): it
    /// sends the command with what the view holds, and the command asks in no sheet.
    public var accepts: Bool { spec["accept"]?.array != nil }

    /// The live names of the acceptors and fields of the view it is the own button of:
    /// what is cleared once its command is done.
    public var clears: [String] { spec["clears"]?.array?.compactMap(\.string) ?? [] }

    /// Where the view it is the own button of holds each argument of its command
    /// (argument -> live name).
    public var reads: [String: String] {
        var out: [String: String] = [:]
        for read in spec["accept"]?.array ?? [] {
            if let arg = read["arg"]?.string, let live = read["live"]?.string { out[arg] = live }
        }
        return out
    }

    /// What a command a view accepts where it stands is given: that it was accepted, as a
    /// sheet's is (`loop/accepted-key`).
    public static let accepted: [String: JSON] = ["moldable/accepted": true]

    /// The name it provides what it holds under, where it holds its value itself.
    public var live: String? { spec["live"]?.string }

    /// The command a new value runs: `value-changed` with the value last — tagged as a
    /// plain value whenever a person typed it (`text-field`, `text-area`) or `plain` says so
    /// (whereas an `option-pane`'s choices carry their own marks — and so do those of a
    /// field that accepts only what it offers, `strict`: a menu of more than a menu holds).
    public func changed(to value: String) -> JSON? {
        guard let base = spec["value-changed"]?.array else { return nil }
        let chosen = kind == "text-field" && spec["strict"]?.bool == true
        let typed = (kind == "text-field" && !chosen) || kind == "text-area" || spec["plain"]?.bool == true
        let arg: JSON = typed ? .value(value) : .string(value)
        return .array(base + [arg])
    }
}

extension PaneContext {
    /// A gadget's activation, through the command loop: a form's button sends what its
    /// fields hold.
    public func activate(_ gadget: Gadget) { session.whenWritten { issue(gadget) } }

    private func issue(_ gadget: Gadget) {
        // (a control never touched gives what it shows: a menu its first or remembered choice)
        if let form = gadget.sending({ session.held($0) ?? session.drawnValue($0) }) {
            // (a view's own button for the command it accepts: the view asked, so no sheet
            // does, and its effects are told where the view holds what it gives)
            if gadget.accepts {
                let reads = gadget.reads
                let clears = gadget.clears
                Task { await session.run(form, acceptedAt: reads, clears: clears) }
            } else {
                run(form)
            }
        } else if let command = gadget.activation {
            run(command)
        }
    }

    /// A gadget's new value, through the command loop; one that holds its value itself
    /// keeps it in the session.
    public func change(_ gadget: Gadget, to value: String) {
        if let live = gadget.live {
            session.setLive(live, value)
            // a choice is given as it is made: where the gadget holds a value edited in
            // place (an :edit pane's), its command runs (text is given by Return or Set)
            if gadget.kind == "option-pane" || gadget.kind == "toggle-button" { commit(live) }
        } else if let command = gadget.changed(to: value) {
            run(command)
        }
    }

    /// What is held under a live name is given, where it is a value edited in place
    /// (`Session.commit(live:)`: nothing is run for any other name).
    public func commit(_ live: String) {
        Task { await session.commit(live: live) }
    }

    /// Whether a gadget can be used: its command, if it issues one, is enabled — asked
    /// as the gadget writes it, so one whose `:when` is about the object the gadget gives
    /// it is answered for that object (as the browser's `client/enablement!`).
    @MainActor
    public func enabled(_ gadget: Gadget) -> Bool {
        gadget.command.map { session.enabled(command: $0) } ?? true
    }

    /// What a gadget holds: its live value, else what it was drawn with.
    func held(_ gadget: Gadget) -> String? {
        gadget.live.flatMap { session.held($0) } ?? gadget.spec["value"]?.string
    }
}

/// A gadget drawn by its class.
public struct GadgetView: View {
    let gadget: Gadget
    let label: String?
    let ctx: PaneContext

    public init(_ spec: JSON, label: String? = nil, ctx: PaneContext) {
        gadget = Gadget(spec)
        self.label = label
        self.ctx = ctx
    }

    public var body: some View {
        // a gadget naming a command that is not enabled cannot be used
        control.disabled(!ctx.enabled(gadget))
    }

    @ViewBuilder private var control: some View {
        switch gadget.kind {
        case "push-button":
            // the action its group is for: as the platform draws a principal action
            if gadget.spec["primary"]?.bool == true {
                Button(gadget.label ?? "") { ctx.activate(gadget) }.buttonStyle(.borderedProminent)
            } else {
                Button(gadget.label ?? "") { ctx.activate(gadget) }
            }
        case "text-field", "text-area":
            // a field that accepts only what it offers (an object of a type, in a
            // command's sheet) is a menu of them: nothing else can be chosen — and of
            // more than a menu can hold (it says so: "complete"), a picker that is
            // searched as it is typed in
            if gadget.spec["strict"]?.bool == true, !(gadget.spec["options"]?.array ?? []).isEmpty {
                if gadget.spec["complete"] != nil {
                    SearchedOptionGadget(gadget: gadget, label: label, ctx: ctx)
                } else {
                    OptionGadget(gadget: gadget, label: label, ctx: ctx, orNone: "")
                }
            } else {
                TextGadget(gadget: gadget, label: label, ctx: ctx).id(gadget.spec["value"]?.string)
            }
        case "option-pane":
            OptionGadget(gadget: gadget, label: label, ctx: ctx)
        case "toggle-button":
            ToggleGadget(gadget: gadget, label: label ?? gadget.label, ctx: ctx)
        case "grid":
            // a new value from the document starts it again, as a text gadget
            GridGadget(gadget: gadget, ctx: ctx).id(gadget.spec["value"]?.string)
        case "file-chooser":
            FileGadget(gadget: gadget, ctx: ctx)
        case "files":
            FilesGadget(gadget: gadget, ctx: ctx)
        default:
            Text("a gadget this port does not draw: \(gadget.kind)").foregroundStyle(.secondary)
        }
    }
}

/// A push-button that closes or clears something, drawn as the platform draws one: an
/// icon, its label said to assistive technology and in its tooltip.
struct DismissGadget: View {
    let gadget: Gadget
    let ctx: PaneContext
    var symbol = "xmark"

    var body: some View {
        Button {
            ctx.activate(gadget)
        } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(.borderless)
        .help(gadget.label ?? "")
        .accessibilityLabel(gadget.label ?? "")
        .fingerSized()
        .disabled(!ctx.enabled(gadget))
    }
}

/// A text field or area: what is typed is its value, given when Return is pressed
/// (a field) or Set is (an area). A new value from the state starts it again (the
/// view's identity is the value), so what was typed and not given does not linger.
private struct TextGadget: View {
    /// A line of the text area, grown with the text size.
    @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 18
    let gadget: Gadget
    let label: String?
    let ctx: PaneContext
    @State private var text: String?

    var body: some View {
        let given = gadget.spec["value"]?.string ?? ""
        // a gadget holding its value itself keeps every keystroke; Return accepts its sheet
        let shown =
            gadget.live == nil
            ? Binding<String>(get: { text ?? given }, set: { text = $0 })
            : Binding<String>(get: { ctx.held(gadget) ?? "" }, set: { ctx.change(gadget, to: $0) })
        let submit = {
            if let live = gadget.live {
                // in a sheet Return accepts it; a value edited in place is given
                Task {
                    if ctx.session.asking != nil { await ctx.session.acceptSheet() } else { await ctx.session.commit(live: live) }
                }
            } else {
                ctx.change(gadget, to: text ?? given)
            }
        }
        if gadget.kind == "text-area" {
            // a text area: its label above it, its placeholder in it while it is empty
            let minHeight = CGFloat(gadget.spec["lines"]?.number ?? 3) * lineHeight
            let placeholder = gadget.spec["placeholder"]?.string
            let accessibility = label ?? placeholder ?? ""
            VStack(alignment: .leading, spacing: 4) {
                if let label { Text(label).font(.callout).foregroundStyle(.secondary) }
                HStack(alignment: .bottom) {
                    Group {
                        if gadget.isCode {
                            CodeTextEditor(
                                text: shown, minHeight: minHeight, placeholder: placeholder,
                                accessibilityLabel: accessibility
                            )
                        } else {
                            proseEditor(
                                text: shown, minHeight: minHeight, placeholder: placeholder,
                                accessibilityLabel: accessibility
                            )
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 6).fill(.background))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                    // held for a sheet: its accepting button takes it (Return is a new line)
                    if gadget.live == nil { Button(gadget.label ?? "Set", action: submit) }
                }
            }
        } else {
            // a field: its label beside it, as the platform labels a control (in a form,
            // its column of labels), and its placeholder in it as its prompt — never the
            // field's title, which a form would draw as a second label (facts#cfa487f0)
            let placeholder = gadget.spec["placeholder"]?.string ?? ""
            let accessibility = label ?? placeholder
            let field = Group {
                if gadget.isCode {
                    CodeTextField(placeholder, text: shown, accessibilityLabel: accessibility, onSubmit: submit)
                } else {
                    TextField(accessibility, text: shown, prompt: placeholder.isEmpty ? nil : Text(placeholder))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(submit)
                        .accessibilityLabel(accessibility)
                }
            }
            if let label {
                LabeledContent {
                    field
                } label: {
                    Text(label)
                }
            } else {
                field
            }
        }
    }

    private func proseEditor(
        text: Binding<String>,
        minHeight: CGFloat,
        placeholder: String?,
        accessibilityLabel: String
    ) -> some View {
        TextEditor(text: text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .padding(4)
            .frame(minHeight: minHeight)
            .overlay(alignment: .topLeading) {
                if text.wrappedValue.isEmpty, let placeholder {
                    Text(placeholder)
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(accessibilityLabel)
    }
}

/// A switch (a check box on the Mac): what it holds is "true" or "false", kept under
/// its live name (a form's field).
private struct ToggleGadget: View {
    let gadget: Gadget
    let label: String?
    let ctx: PaneContext

    var body: some View {
        let on = Binding<Bool>(
            get: { ctx.held(gadget).map { $0 == "true" } ?? (gadget.spec["value"]?.bool ?? false) },
            set: { ctx.change(gadget, to: $0 ? "true" : "false") })
        Toggle(label ?? "", isOn: on)
            #if os(macOS)
        .toggleStyle(.checkbox)
            #endif
    }
}

/// A choice among more options than a menu can hold: a button that says what is chosen
/// and opens a list searched as it is typed in — those that fit what was typed, the
/// first of them shown. Online they are asked of the server as the browser's field
/// asks (`Session.completions(asking:for:)`: the graph function `options`, over all the
/// source holds now); meanwhile, and wherever the server is not asked or does not
/// answer, they are found by the core among the options the pane came with
/// (`Core.completions`). Choosing one gives its value; "None" gives the empty value.
private struct SearchedOptionGadget: View {
    /// What was found for a text typed.
    private struct Found {
        let text: String
        let options: [JSON]
        let total: Int
    }

    let gadget: Gadget
    let label: String?
    let ctx: PaneContext
    @State private var choosing = false
    @State private var text = ""
    /// What the options the pane came with give for what is typed, found before the list is
    /// shown; that for what was typed before, until it is found.
    @State private var near: Found?
    /// The server's answer for what is typed, once it has come.
    @State private var answered: Found?
    /// What the value chosen is called, where it was chosen here: an option the server
    /// found may be one the pane did not come with.
    @State private var called: (value: String, text: String)?

    private var options: JSON { gadget.spec["options"] ?? [] }

    /// What the chosen value is called: its option's text.
    private var chosen: String? {
        guard let held = ctx.held(gadget), !held.isEmpty else { return nil }
        if let called, called.value == held { return called.text }
        return options.array?.first { $0["value"]?.string == held }?["text"]?.string ?? held
    }

    /// What the list shows: the server's answer for what is typed, else — until it
    /// comes, or where there is none — what the pane's own options give.
    private var found: (options: [JSON], total: Int) {
        if let answered, answered.text == text { return (answered.options, answered.total) }
        return (near?.options ?? [], near?.total ?? 0)
    }

    var body: some View {
        let button = Button {
            Task {
                await findNear("")
                text = ""
                answered = nil
                choosing = true
            }
        } label: {
            HStack {
                Text(chosen ?? "Choose…").lineLimit(1)
                Image(systemName: "magnifyingglass").imageScale(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .sheet(isPresented: $choosing) { list }
        if let label, !label.isEmpty {
            LabeledContent(label) { button }
        } else {
            button
        }
    }

    private var list: some View {
        let found = found
        return NavigationStack {
            List {
                if text.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("None") { choose("", called: "") }.foregroundStyle(.secondary)
                }
                ForEach(Array(found.options.enumerated()), id: \.offset) { _, o in
                    let value = o["value"]?.string ?? ""
                    Button {
                        choose(value, called: o["text"]?.string ?? value)
                    } label: {
                        HStack {
                            Text(o["text"]?.string ?? value)
                            Spacer()
                            if value == ctx.held(gadget) { Image(systemName: "checkmark") }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if found.total > found.options.count {
                    Text("Showing \(found.options.count) of \(found.total): type to find the rest")
                        .font(.caption).foregroundStyle(.secondary)
                } else if found.options.isEmpty {
                    Text("None fits that").foregroundStyle(.secondary)
                }
            }
            .searchable(text: $text, prompt: label.map { "Find \($0)" } ?? "Find")
            .navigationTitle(label ?? "Choose")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = false } }
            }
            // the server is asked for what is typed once typing rests a moment; an
            // answer to what is no longer typed is not shown (the task is cancelled)
            .task(id: text) {
                let typed = text
                if near?.text != typed { await findNear(typed) }
                if !typed.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
                guard !Task.isCancelled else { return }
                let out = await ctx.session.completions(asking: gadget.spec, for: typed)
                guard !Task.isCancelled else { return }
                answered = Found(text: typed, options: out.options, total: out.total)
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 440)
        #endif
    }

    private func findNear(_ typed: String) async {
        let out = await ctx.session.completions(of: options, for: typed)
        if !Task.isCancelled { near = Found(text: typed, options: out.options, total: out.total) }
    }

    private func choose(_ value: String, called text: String) {
        called = value.isEmpty ? nil : (value, text)
        ctx.change(gadget, to: value)
        choosing = false
    }
}

/// A menu of options: choosing one gives its value; "none" is the value of choosing
/// nothing (the browser's "—").
private struct OptionGadget: View {
    let gadget: Gadget
    let label: String?
    let ctx: PaneContext
    /// What choosing nothing gives, where the gadget does not say (a field that completes).
    var orNone: String?

    var body: some View {
        let options = gadget.spec["options"]?.array ?? []
        let none = gadget.spec["none"]?.string ?? orNone
        let selection = Binding<String>(
            get: { ctx.held(gadget) ?? none ?? "" },
            set: { ctx.change(gadget, to: $0) })
        let picker = Picker(label ?? "", selection: selection) {
            if let none { Text("—").tag(none) }
            ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                Text(o["text"]?.string ?? "").tag(o["value"]?.string ?? "")
            }
        }
        // its share of the row, not the width of its longest option
        .labelsHidden()
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .trailing)
        if let label, !label.isEmpty {
            LabeledContent(label) { picker }
        } else {
            picker.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
