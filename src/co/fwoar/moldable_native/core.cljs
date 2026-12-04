(ns co.fwoar.moldable-native.core
  "The core a native port runs for the framework's own application: the framework's
  portable code compiled for a JavaScript engine with no page — JavaScriptCore in
  the iOS and macOS apps, node in this library's tests — as one script that leaves
  `moldableCore` on the global (co.fwoar.moldable-native.api says what it offers).

  What an object is, is the framework's own application's (co.fwoar.moldable.objects):
  an entity with an :object/id. An application with objects of its own builds its
  own core the same way, telling the framework what they are (the wiki's:
  wiki.native)."
  (:require [co.fwoar.moldable.graph :as g]
            [co.fwoar.moldable.objects :as objects]
            [co.fwoar.moldable-native.api :as api]))

(g/adapt! objects/adapter)
(api/install!)
