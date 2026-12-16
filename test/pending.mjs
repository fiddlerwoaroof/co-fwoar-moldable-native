// The views a pane tree leaves pending, asked of the core as a port does it: the tree is drawn
// here, and each view with "pending" is handed to viewAsked, then what the store answers (given
// in the inputs, by the view's tag) to viewAnswered, then asked again; where the core says to
// draw it, viewDrawn.
//
//   node test/pending.mjs BUNDLE INPUTS.json   ({snapshot, library, document, drawn, answers})
import fs from "node:fs";
import vm from "node:vm";

const [bundle, inputs] = process.argv.slice(2);
vm.runInThisContext(fs.readFileSync(bundle, "utf8"), { filename: bundle });
const core = globalThis.moldableCore;
const { snapshot, library, document, drawn, answers } = JSON.parse(fs.readFileSync(inputs, "utf8"));
core.load(JSON.stringify(snapshot));
core.setLibrary(library);
const read = (s) => (s === null || s === undefined ? null : JSON.parse(s));
const pending = []; // (a view pending in two places is one question)
const seen = new Set();
const walk = (x) => {
  if (x === null || typeof x !== "object") return;
  if (!Array.isArray(x) && x.pending && !seen.has(JSON.stringify(x.pending))) {
    seen.add(JSON.stringify(x.pending));
    pending.push(x);
  }
  Object.values(x).forEach(walk);
};
walk(JSON.parse(core.panesJSON(document.source, JSON.stringify(document.state || {}))).root);
const said = JSON.stringify(drawn);
const out = pending.map((entry) => {
  const e = JSON.stringify(entry);
  const asked = read(core.viewAsked(said, e));
  if (asked && asked.draw) return { entry, asked, drawn: read(core.viewDrawn(said, e)) };
  // (the library and the schema come once, with the first answer)
  const { frame, ...rest } = answers[entry.pending.view];
  const answer = asked.request.body.have ? rest : { ...rest, frame };
  return { entry, asked, made: read(core.viewAnswered(said, e, JSON.stringify(answer))), again: read(core.viewAsked(said, e)) };
});
process.stdout.write(JSON.stringify(out));
