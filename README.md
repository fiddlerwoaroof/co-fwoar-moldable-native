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

**The core** (`src/co/fwoar/moldable_native/core.cljs`): the framework's portable code
compiled into one script for a JavaScript engine with no page: JavaScriptCore on iOS
and macOS. A port draws; the core makes what it draws, with the same code the server
uses, so a pane tree made on a device cannot differ from one the server would make. It
leaves one object on the global:

```js
moldableCore.load(snapshot)          // the graph, as the server writes it ({db, schema})
moldableCore.setLibrary(sources)     // composite components: {tag: EDN text}
moldableCore.panes(source, state)    // a document (EDN text) in a state -> its pane tree
moldableCore.panesJSON(source, state) // the same, as a JSON string
```

An object is the framework's own application's (`co.fwoar.moldable.objects`): an entity
with an `:object/id`.

**The conformance test**: for every document the framework comes with, and one that
uses each pane drawn natively, the pane tree the core makes (evaluated by node as one
plain script, as JavaScriptCore evaluates it) must equal the server's.

To come: the SwiftUI and AppKit ports (a Swift package), and the transport to a server.

## Building and testing

```
./build.sh       # compile the core: resources/co/fwoar/moldable_native/moldable-core.js (committed)
clojure -M:dev:test -e "(require 'co.fwoar.moldable-native.conformance-test) (clojure.test/run-tests 'co.fwoar.moldable-native.conformance-test)"
```

The test needs `node`. It tests the core as built, so run `./build.sh` first after
changing this library's ClojureScript or the framework's portable code.

`deps.edn` names the framework by the commit it was published at. Beside the framework
in one repository (`../moldable`), the `:dev` alias uses that copy, and `./build.sh`
compiles from it.

**A release build needs datascript's externs** (`shadow-cljs.edn`): without them datom
fields are renamed and every query silently returns nils. The conformance test catches
it.
