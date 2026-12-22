// The core brings a copy up to date by difference, as JavaScriptCore would run it: one
// script, no modules, no page. Given a file of inputs ({snapshot, version, first, nodes}:
// the copy, its version, the server's first answer, and every node of the server's tree
// by hash, which a walk is answered from as POST /api/sync-nodes would), print
// {ask, rounds, said, snapshot} as JSON.
//
//   node test/sync.mjs BUNDLE INPUTS.json
import fs from "node:fs";
import vm from "node:vm";

const [bundle, inputs] = process.argv.slice(2);
vm.runInThisContext(fs.readFileSync(bundle, "utf8"), { filename: bundle });
const core = globalThis.moldableCore;
const { snapshot, version, first, nodes } = JSON.parse(fs.readFileSync(inputs, "utf8"));
core.load(JSON.stringify(snapshot));
const ask = JSON.parse(core.syncAsk(version));
let said = JSON.parse(core.syncTake(JSON.stringify(first), version));
let rounds = 0;
while (said.ask && rounds < 20) {
  const { root, want } = said.ask.body;
  const sent = {};
  for (const h of want) if (nodes[h]) sent[h] = nodes[h];
  said = JSON.parse(core.syncTake(JSON.stringify({ root, nodes: sent }), version));
  rounds++;
}
process.stdout.write(JSON.stringify({ ask, rounds, said, snapshot: said.done ? core.syncSnapshot() : null }));
