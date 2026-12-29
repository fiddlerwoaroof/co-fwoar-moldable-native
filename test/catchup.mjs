// A port's part in bringing the copy along, played against the core as JavaScriptCore
// would run it: the port carries each request the core asks for (syncStep) and hands
// back what came — it decides nothing. Given a file of inputs ({snapshot, version,
// holds, first, whole, nodes, gone, fails}: the copy and the version it is kept at;
// whether the outbox holds a write; the server's answer to the copy's first request and
// to a request for the whole, each {status, kind, mark, body}; every node of the
// server's tree by hash; the round of a walk the server answers 409 at; the request
// that never comes back; again: after an attempt that failed, another is begun over the
// same core, the copy not loaded again), print {asked, did, events, root} as JSON: every request
// asked, what the catching up came to, the trace's events, and the copy the core then
// holds (syncSnapshot) where it was to be adopted.
//
//   node test/catchup.mjs BUNDLE INPUTS.json
import fs from "node:fs";
import vm from "node:vm";

const [bundle, inputs] = process.argv.slice(2);
vm.runInThisContext(fs.readFileSync(bundle, "utf8"), { filename: bundle });
const core = globalThis.moldableCore;
const { snapshot, version = null, holds = false, first, whole, nodes = {}, gone = 0, fails = 0, again = false } = JSON.parse(fs.readFileSync(inputs, "utf8"));
const events = [];
core.traced((text) => events.push(JSON.parse(text)));

const asked = [];
let rounds = 0;
// the server: what it answers a request
function serve(ask) {
  if (ask.method === "GET") return ask.query && ask.query.whole ? whole : first;
  rounds++;
  if (rounds === gone) return { status: 409, body: JSON.stringify({ error: "no tree here now" }) };
  const { root, want } = ask.body;
  const sent = {};
  for (const h of want) if (nodes[h]) sent[h] = nodes[h];
  return { status: 200, body: JSON.stringify({ root, nodes: sent }) };
}

let loaded = false;
let state = null;
const step = (said) => {
  const out = JSON.parse(core.syncStep(state === null ? null : JSON.stringify(state), JSON.stringify(said)));
  if (out.state) state = out.state;
  return out;
};
let out, last = null;
for (let attempt = 0; attempt < (again ? 2 : 1); attempt++) {
if (attempt > 0 && out.do !== "failed") break;
state = null;
out = step({ op: "begin", version, holds });
for (let guard = 0; guard < 100 && !out.do; guard++) {
  if (out.ask) {
    asked.push(out.ask);
    if (asked.length === fails) { out = step({ op: "failed", error: "The request timed out." }); continue; }
    last = serve(out.ask);
    if (!last) { out = step({ op: "answer", status: 404 }); continue; }
    const error = last.status === 200 ? undefined : (JSON.parse(last.body || "{}").error || "");
    // (a walk's answer goes, with its body, to the core that has the copy)
    out = step({ op: "answer", status: last.status, kind: last.kind, mark: last.mark, error, ...(out.walk ? { body: last.body } : {}) });
  } else if (out.take) {
    // (the copy is loaded where the answer is taken)
    if (snapshot && !loaded) { core.load(JSON.stringify(snapshot)); loaded = true; }
    out = step({ op: "take", body: last.body, version: snapshot ? version : null });
  } else break;
}
}
process.stdout.write(JSON.stringify({
  asked, did: out, events, rounds,
  kept: out.do === "whole" ? last.body : out.do === "adopt" ? core.syncSnapshot() : null,
}));
