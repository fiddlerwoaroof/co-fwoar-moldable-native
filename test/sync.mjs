// The core brings a copy up to date by difference, as JavaScriptCore would run it: one
// script, no modules, no page. Given a file of inputs ({snapshot, version, first, nodes}:
// the copy, its version, the server's first answer, and every node of the server's tree
// by hash, which a walk is answered from as POST /api/sync-nodes would), print
// {ask, rounds, said, snapshot} as JSON. With `abandon` (a number), the attempt is given up
// on after that many rounds of its walk and another begun over the same core — the copy
// not loaded again: the server's first answer is taken once more.
//
//   node test/sync.mjs BUNDLE INPUTS.json
import fs from "node:fs";
import vm from "node:vm";

const [bundle, inputs] = process.argv.slice(2);
vm.runInThisContext(fs.readFileSync(bundle, "utf8"), { filename: bundle });
const core = globalThis.moldableCore;
const { snapshot, version, first, nodes, abandon = null } = JSON.parse(fs.readFileSync(inputs, "utf8"));
core.load(JSON.stringify(snapshot));
const ask = JSON.parse(core.syncAsk(version));
let said = JSON.parse(core.syncTake(JSON.stringify(first), version));
let rounds = 0, abandoned = false;
while (said.ask && rounds < 20) {
  if (abandon !== null && !abandoned && rounds === abandon) {
    abandoned = true;
    said = JSON.parse(core.syncTake(JSON.stringify(first), version));
    continue;
  }
  const { root, want } = said.ask.body;
  const sent = {};
  for (const h of want) if (nodes[h]) sent[h] = nodes[h];
  said = JSON.parse(core.syncTake(JSON.stringify({ root, nodes: sent }), version));
  rounds++;
}
process.stdout.write(JSON.stringify({ ask, rounds, said, snapshot: said.done ? core.syncSnapshot() : null }));
