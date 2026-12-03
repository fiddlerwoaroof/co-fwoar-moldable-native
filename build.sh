#!/usr/bin/env bash
# Build the core a native port runs (co.fwoar.moldable-native.core): the framework's
# portable code compiled for a JavaScript engine, installed, committed, as
# resources/co/fwoar/moldable_native/moldable-core.js.
#
#   ./build.sh
#
# Run it after editing the ClojureScript under src/ or the framework's portable code. It
# needs the clojure CLI and a JDK; shadow-cljs comes from the :cljs alias. Beside the
# framework (../moldable) it is compiled from that copy (the :dev alias).
set -euo pipefail
cd "$(dirname "$0")"

sha() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

aliases=":cljs"
[ -d ../moldable/src ] && aliases=":dev:cljs"
out=resources/co/fwoar/moldable_native
mkdir -p "$out"
clojure -M$aliases -m shadow.cljs.devtools.cli release core

# The first line says what the script was compiled from: a hash of its sources, the
# framework's portable ones beside it, and the build's configuration.
# (as wiki check-links hashes them: every .cljc and .cljs file directly in each directory)
srcs() { for d in "$@"; do ls "$d" | grep -E '\.clj[cs]$' | sed "s|^|$d/|"; done; }
stamp=$( { srcs src/co/fwoar/moldable_native
           [ -d ../moldable/src ] && srcs ../moldable/src/co/fwoar/moldable
           printf '%s\n' deps.edn shadow-cljs.edn; } \
         | LC_ALL=C sort | while read -r f; do sha "$f"; done | sha | cut -c1-64 )
{ echo "// moldable-native-inputs: $stamp (./build.sh) — generated, do not edit"
  cat target/core/moldable-core.js; } > "$out/moldable-core.js"
echo "installed $out/moldable-core.js (inputs $stamp)"
