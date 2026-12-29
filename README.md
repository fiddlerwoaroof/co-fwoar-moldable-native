# co.fwoar/moldable-native

[Moldable UIs](https://github.com/fiddlerwoaroof/co-fwoar-moldable) drawn with a
platform's own controls: the iOS and macOS apps' half of the framework.

A moldable UI is a document of Datalog queries and a tree of components. On the web
the framework draws it as HTML. Here the same document is drawn natively, in CLIM's
terms:

| CLIM | Here |
|---|---|
| the frame's panes, abstract | the **pane tree**: `co.fwoar.moldable.ui/panes`, the document as data |
| the frame manager | each port's registry: which native view draws which kind of pane |
| a port | the HTML renderer (the framework's), SwiftUI and AppKit (to come, here) |

A pane the port has no native view for carries the HTML the framework draws for it, so
every document can be shown from the start.

## What is here so far

**The core** (`src/co/fwoar/moldable_native/core.cljs`, over the API in `api.cljs`): the
framework's portable code compiled into one script for a JavaScript engine with no page:
JavaScriptCore on iOS and macOS. An application with objects and components of its own
builds its own core the same way: it tells the framework what its objects are, may
`configure!` what its drawings are given (answered, where the port must answer, through
the host object the port sets, `moldableHost`; Swift's `Core.provide`), and calls
`install!`. A port draws; the core makes what it draws, with the same code the server
uses, so a pane tree made on a device cannot differ from one the server would make. It
leaves one object on the global:

```js
moldableCore.load(snapshot)          // the graph, as the server writes it ({db, schema})
moldableCore.setLibrary(sources)     // composite components: {tag: EDN text}
moldableCore.panes(source, state)    // a document (EDN text) in a state -> its pane tree
moldableCore.panesJSON(source, state) // the same, as a JSON string
moldableCore.viewAsked(drawn, entry)            // a view an inspector left "pending": its pane, what to POST for it, or {draw}
moldableCore.viewAnswered(drawn, entry, answer) // the store's answer to that -> {view objects}
moldableCore.viewDrawn(drawn, entry)            // the view made over the graph loaded -> {view objects}
moldableCore.gesture(table, tested, presentation, gesture) // what a gesture runs (JSON text in and out)
moldableCore.menu(table, tested, presentation)              // the menu it raises
moldableCore.answers(table, tested, state, context, labels, presentations, commands) // all a port draws presentations and gadgets by, in one call
moldableCore.run(table, command, given, state)              // what running a command does
moldableCore.applicable(source, objects, state)             // tested translators — and, given the state, the commands that say :when — answered here
moldableCore.disabled(table, tested)                        // the commands that may not be run now, by name
moldableCore.withheld(table)                                // why, for those the session was not given the operations for
moldableCore.bareKeys(table, tested, state)                 // the keys pressed with no modifier that run a command now: {key: command}
moldableCore.address(table, frame, path)                    // what an address runs, by the frame's routes
moldableCore.executed(table, frame, command, given)         // where a command that ran is shown ({path history})
moldableCore.followAsked(pane)                              // what to ask to keep a pane whose source says :follow current ({path body key}), or null
moldableCore.followAnswered(pane, payload)                  // an event of that stream -> {do: "draw", pane} or {do: "keep"}
```

**A tool's mode, and the designer.** While a tool is shown its own commands are in force
over the table, they set its own state, and it says which of them apply (`inMode`,
`modeTested`, `runInMode`; `co.fwoar.moldable-native.loop`). The designer is one
(`co.fwoar.moldable-native.designer`, over the framework's `working-copy` and `designing`):
`designerOpening(address)` says what to read, `designerOpened(opening, answers)` and
`designerStep(command, frame)` answer `{shown effects canvas}` — what to draw, what to ask
the server and which command takes the answer, and the working copy's pane tree where it
was drawn again. The core keeps the designer's state: one designer to a core.

**One view at a time.** An inspector's pane has the pane of the view it shows; each other
view is an entry with `"pending"` and no `"pane"`. A port that shows one hands the entry to
the core with the UI it is in (`{name state basis offline}`; `Session.view`): the core has
the pane, says what to post to the store, or makes it from the copy. The port decides
nothing, and draws nothing else again.

The last of them are the command loop (`co.fwoar.moldable-native.loop`, portable): the
framework's interaction model decides what a tap runs; a command's state effects are
applied, every other effect is handed back to the host, and a missing argument is
reported rather than guessed.

**When a command is enabled.** A command says when it applies, and a port never decides
it: `:ops`, the operations the session's capability must hold, and `:when`, a query over
the state the UI is in. Both are answered away from the port and one predicate reads the
answers (`co.fwoar.moldable.interact/enabled?`, here `loop/disabled` and
`moldableCore.disabled`):

- the **table** a tree comes with says what the session may do (`"ops"`, where the server
  bound them from the request's token) and, for each command, the operations it needs
  (`"ops"`) and whether it has a condition (`"tested": true` — the query itself stays
  where the graph is);
- the **answers** say which conditions hold: every pane tree comes with them for the state
  it was drawn in (`"tested": {"commands": {name: true}}`; `PaneTree.enabledCommands`), and
  `applicable(source, objects, state)` — the server's `POST /api/ui-applicable` with
  `state` — answers them again beside the tested translators'. `Session` asks with the
  state it shows (`Transport.applicable(name:objects:state:)`), keeps what the server said
  of that state (`Displayed.Document.holds`) and, until it has said anything, what the
  tree came with (`Session.applying`);
- a command that is not enabled is **not run** (`run` answers `{"disabled": {"command",
  "doc"}}`), has no key, is in no menu and no palette, and a translator to it does not
  apply. `Session.disabledCommands` is the core's answer, worked out before the
  tree is shown and again when the table or the answers change: a gadget is drawn `.disabled` (`PaneContext.enabled`), as are a menu
  bar's entry and a toolbar's item (`Session.enabled(name)`).

Where nobody says what the session may do (the core offline, a document drawn at the
command line) nothing is held back for want of an operation; the server still refuses
what a token does not allow. An HTML island comes with its gadgets already marked
(`disabled`, `aria-disabled`), since the server draws a gadget as its command stands.

An object is the framework's own application's (`co.fwoar.moldable.objects`): an entity
with an `:object/id`.

**Writes, kept while the server is away.** A command's effect that writes is not posted
by the port: it asks `outboxEffect(effect)` whether the effect is a write (`{"step" …}`;
null for any other, `{"lacks" why}` for one that cannot be made), gives the step an id it
makes (a UUID) and hands it to `outboxStep(held, step)` with the outbox it holds — JSON
text the core answers as `"state"`. The answer says what to do: `"keep"` (write this
durably, first), `"send"` (carry this request, and hand back its answer — the request's
`"under"`, the status, the `Write-Outcome` and `Write-Pairing` headers, the body — or
that none came, as the step `{"op" "answer" …}`),
`"again"` (ask `{"op" "send"}` when the server may be there again), `"refresh"` (bring the
copy along now), `"tell"` and `"note"` (what to say). The queue, the order, what is sent
again, what a refusal or a conflict becomes (a draft, made again, settled with what the server holds — the effect
`outbox-settle`, a draft and the text to send — or let go of from the UI `outbox`) are `co.fwoar.moldable.outbox`'s, a pure reducer of the specification's steps
(`spec/sync/SyncWrites.tla`); the port keeps a text and carries requests. **A write names
the pairing it is sent under**: the server says the name of the pairing in force on every
answer to a paired device (`Write-Pairing`), the port hands what each answer says of it to
the core — a write's with its answer, any other's as the step `{"op" "paired" "name"
header "under" n}`, the header as it is, absent included, and `n` the pairing the device
was on when it made that request (`"pairing"` of the outbox it held then, 0 where it had
none) — and the core puts the last name heard on each write it sends. A write that
arrives after the device was paired again is refused by the server for the name it
carries, and a refusal of a sending under a pairing since ended is not taken: the write
is sent again. Once a name is heard, another is taken only from the server's refusal of a
sending that named the present one (an answer may come late, and name a pairing since
ended): the device is on that one from then, and the write goes again. **No write is sent while the core knows no
name** (none heard yet, or the port said `{"op" "paired"}` with no name: paired again,
not told): a step then answers `"ask"` in `"send"`'s place — a read to carry for its
answer's `Write-Pairing` header alone (`GET /api/session`; the copy is not brought along
by it) — and the port hands back `{"op" "asked" "under" (the ask's) "status" "pairing"
header "body"}`, or `"error"` where none came. A refusal of it (401, 403) refuses the
oldest write as its sending would have been refused — a draft — and asks for the next. A
write that would replace a thing another queued write changes (a page saved behind a
passage of it marked), or change one another replaces, is declined and said
(`"did" "refused"`, `"tell"`). A server that answers the ask and names none (the framework's own application) is written to as before. A host that
answers `outbox()` with the text it holds has its writes drawn over the copy
(`outbox/lay`: the copy kept is never changed), the panes that show a queued write's
object marked (`"unsent"`), and the `outbox` UI filled. The copy's catching up is asked
the same way, a step at a time (`syncStep(state, said)`: `loop/catch-up`), and is held
while a write is queued. It begins with what the outbox said last (`"holds"`, `"settled"`),
is told of each answer whether it has the header `Graph-Behind` (`"behind"`: the server's
graph was not built since its last write), and ends, where the copy was brought along or
found current, with `"refreshed"`: the step to hand `outboxStep` once the copy is kept. A
write applied stays laid over the copy until a graph that has it was sent; with `"again"`
the copy is brought along once more in a while.

**Threads (Swift).** A core is called on one thread only, the one its `CoreRoom` has for
it, never on the main thread, and in a JavaScript machine of its own. A session has two, of
the same script: `session.room` answers what a hand does (a gesture, a menu, a command, an
address) and has no graph; the other has the copy's graph and the components, and makes every
drawing made on the device. So a tap waits for no drawing and no copy being taken up. A port
asks the first with `await session.room.ask { try $0.… }`, in order, and the second by
`guard let graph = await session.readied()`, once for all that makes one drawing: a newer
copy is loaded into a core beside the one in use, which it replaces when it is ready. The
copy is loaded when something first reads it, not because there is one. What an application's
core offers (`offer!`) that reads the graph is asked with `Session.offeredByGraph`, all else
with `offered`; both cores ask the one host, each on its own thread. What the two cost is
printed by WikiKit's `CoreCostsTests` over a copy `MOLDABLE_COPY` names.
**A view never asks**: it reads `Session.answer(for:)`, `enabled(_:)`, `toolbarRows`,
`said(_:_:)`, which were worked out before the tree was shown and are published with it; panes
drawn apart from the tree (a card, a sheet) are given to `Session.ready` first. A host's answer
(`Core.provide`, `Session.provide`) is called on the core's thread, so it is `@Sendable`. What
asks the core and then changes the session by the answer does so in a turn
(`Session.inTurn`), which is never taken inside another. Files of the copy are read and
written by `OfflineCache.ask` and `later`. `MainThreadWatch.watching { … }` returns what of all this
ran on the main thread, for a test to fail by; Instruments shows the same as signposts
(subsystem `co.fwoar.moldable`).

**A followed source.** A view whose source says `:follow` (work going on in the
background) is kept current while it is on screen, on the session's one stream of the
server's (facts#e0a96377): the core says what to ask for a pane (`followAsked`), what
requests make the stream carry what is followed (`followRequests`: opened once with the
sources followed, then subscribed to and let go of as panes come and go), whose an event
is (`followEvent`), what a refusal means (`followRefused`), and makes the pane again from
each event (`followAnswered`, asking `interact/underneath` with `follows`); the session
sends the requests through its transport and hands each pane made to what follows its
key (`Session.following`: Server-Sent Events, over HTTP or Iroh), and a port draws the
pane it is given, its source let go of when the view goes (`FollowedPane`). A page never
says it follows.

**The conformance test**: for every document the framework comes with, and one that
uses each pane drawn natively, the pane tree the core makes (evaluated by node as one
plain script, as JavaScriptCore evaluates it) must equal the server's.

**MoldableKit** (`swift/`), a Swift package:

| Target | What it holds |
|---|---|
| `MoldableCore` | the JSON model and the pane tree, the core in JavaScriptCore (`Core`) on a thread of its own (`CoreRoom`, an actor: `Session.room`, and one for the graph and its drawings, `Session.graph`), what views need of it worked out before a tree is shown (`Session.can`), `HTTPTransport` and `LocalTransport`, `OfflineCache` (a server's graph, components and UIs kept on the device), `Session.follow` (a link, through the application's route table) and `Session.handle` (the application's own effects), and `Session`: the one command loop a window's views go through, which reads from the copy when the server is out of reach. Online, the server says which tested translators apply (`POST /api/ui-applicable`), and a UI drawn again is asked for with the tokens of the panes held (`tokens=1`, then `POST /api/ui-panes` with `known`): the server leaves those out and `PaneTree.reusing` puts them back. Live data — what a component provides as things change (what is being shown, the heading being read, the commands in a toolbar) — is asked of the session by the name the providing pane says (`Session.rows(of:)`, `followed`, `marked(among:)`; `Session+Live.swift`): what is being shown is the core's to say (`loop/current`: a route at a fixed address by its own key first), followers mark by key alone, and an application answers for its own (`provide(live:)`, `publish`); what a gadget holds is a live source of one row under the gadget's name (`setLive`, `held`), and the platform's toolbar is made of the rows the frame's `:commands` provides (`toolbarRows`; in `MoldableSwiftUI`, `Session.toolbarCommands`) |
| `MoldableSwiftUI` | the SwiftUI port: its `FrameManager` (`register(tag) { pane, ctx in … }`), a concrete pane for each of the framework's native panes, presentations (a tap is `select`, the context menu — a right click, a long press — is the core's menu; a pane's `"presents"` makes the whole of it one, `Region`), the widths of tables' columns and of panes (`Widths`), the HTML island The `:markdown` pane is drawn natively from the page's document (`Markdown.swift`); an application adds its dialect's nodes through `FrameManager.markdown`. |
| `moldable-app` | the generic Mac app: a server's UIs in a sidebar, the one chosen drawn |
| `Apps/Moldable.swiftpm` | the generic iOS app (an app package, which Xcode builds): a server's address, then its UIs; phone layouts are the port's own, chosen by each pane's box |

Its tests run the core in JavaScriptCore over `Tests/MoldableKitTests/Fixtures/` (the
conformance test's documents: the trees must be the server's), drive taps through a
session, draw a document to an image, and, where `MOLDABLE_SERVER` names a server,
draw every UI it serves, tap one over HTTP, copy them all and draw them again with the
server out of reach.

`co.fwoar.moldable-native.iroh` is the server's side of Iroh, on the JVM
(`computer.iroh:iroh`): HTTP/1.1 over one bidirectional stream per request, handed to a
Ring handler, with the endpoint the connection proved in the request and a paired device's
token put in place of whatever it sent. Its loopback test binds real endpoints, whose port
mapper asks the local router for a mapping, so it runs only when asked:

```sh
MOLDABLE_IROH_LIVE=1 clojure -M:dev:test -e "(require 'co.fwoar.moldable-native.iroh-test) (clojure.test/run-tests 'co.fwoar.moldable-native.iroh-test)"
```

`swift-iroh/` is **MoldableIroh**, the apps' side, a package of its own so MoldableKit
depends on nothing: `HTTPTransport` carried over Iroh (an `HTTPExchange`, one stream per
request), the device's key in the Keychain (`DeviceKey`), a server named by its ticket or id
(`IrohServer`), and pairing with the code `wiki pair` shows (`PairingCode`,
`IrohTransport.pair`). It brings in IrohLib (iroh-ffi 1.2.0, a prebuilt framework of about
40 MB). Its live test asks a server a ticket names:

```sh
swift-iroh/swift.sh test                                   # offline: nothing bound
MOLDABLE_IROH_TICKET=endpoint… swift-iroh/swift.sh test    # a server that serves this device
```

**The designer on the Mac** is a window of its own (`DesignerWindow`, over `Designer` in
MoldableCore): the outline a source list, the working copy drawn, the properties an
inspector, Undo, Redo and Save the menus'. `.inputContext` opens it when a command says
`design` or `design-ui`; an app adopts `MoldableAppDelegate` so that quitting asks about what
is not saved. The server must answer `POST /api/ui-draft` with `"form": "panes"`; over one
that does not, and on iOS, the server's own designer is shown in a sheet. To see it without
running the app:

```sh
MOLDABLE_SNAPSHOTS=/some/directory swift/swift.sh test --filter DesignerWindowTests   # designer.png, designer-edited.png, designer-empty-view.png, designer-library.png, designer-sources.png, designer-state.png, designer-edn.png
```

To come: the AppKit port.

## Building and testing

```
./build.sh       # compile the core: resources/co/fwoar/moldable_native/moldable-core.js (committed)
clojure -M:dev:test -e "(require 'co.fwoar.moldable-native.conformance-test) (clojure.test/run-tests 'co.fwoar.moldable-native.conformance-test)"
```

The test needs `node`. It tests the core as built, so run `./build.sh` first after
changing this library's ClojureScript or the framework's portable code.
The others are run the same way: `loop-test`, `writes-test` (pure), and — against the core
as built — `sync-test`, `designer-test`, `outbox-test` (a port played in node,
`test/outbox.mjs`: writes queued with no server, the app killed, the queue drained,
answers lost and come twice, a conflict, a refusal, redo and discard, a request and an
answer that arrive after the device was paired again, the name asked for before a write
is sent) and `catch-up-test`.

```
clojure -M:dev:test -m co.fwoar.moldable-native.fixtures   # write the Swift tests' fixtures again
swift/swift.sh test                                         # the Swift package's tests
MOLDABLE_SERVER=http://127.0.0.1:8799 swift/swift.sh test   # …and against a running server
                                                            # (MOLDABLE_HTML_PAGE: the address its HTML version test opens)
swift/swift.sh run moldable-app [SERVER]                    # the Mac app
swift/swift.sh bundle                                       # …as swift/.build/app/Moldable.app
(cd swift && ./swift.sh xcodebuild -scheme MoldableKit-Package -destination 'generic/platform=iOS Simulator' build)
(cd swift/Apps/Moldable.swiftpm && ../../swift.sh xcodebuild -scheme Moldable -destination 'generic/platform=iOS Simulator' build)
```

The iOS app's bundle identifier is a placeholder: set your own, and your team, to sign it.

`swift.sh` runs Xcode's toolchain with none of the shell's environment (a nix
development shell sets an SDK Xcode's Swift cannot use). `bundle` makes the Mac app a
`.app` (the release binary, its resource bundles in `Contents/Resources`, an
`Info.plist`, an ad hoc signature unless `$SIGN_IDENTITY` names one).

Layout is swift-format's (`.swift-format`) and the rest swiftlint's (`.swiftlint.yml`),
both configured here for `swift/` and `swift-iroh/`: `swift-format lint --strict` and
`swiftlint lint --strict` from this directory report nothing. In a manifest, a blank line
keeps the `// swift-tools-version` comment off the imports, or sorting them moves one above
it. The fixtures test
(`co.fwoar.moldable-native.fixtures`) fails while the fixtures are not what the server
makes now. The package's copy of the core is a link to the built one, not a copy.

`deps.edn` names the framework by the commit it was published at. Beside the framework
in one repository (`../moldable`), the `:dev` alias uses that copy, and `./build.sh`
compiles from it.

**A release build needs datascript's externs** (`shadow-cljs.edn`): without them datom
fields are renamed and every query silently returns nils. The conformance test catches
it.
