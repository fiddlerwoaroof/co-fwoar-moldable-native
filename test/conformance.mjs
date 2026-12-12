// The core, evaluated as JavaScriptCore will evaluate it: one script, no modules, no page.
// Given a file of inputs ({snapshot, library, documents: [{name, source, state}], views}), print
// each document's pane tree, by name, as JSON.
//
//   node test/conformance.mjs BUNDLE INPUTS.json
import fs from "node:fs";
import vm from "node:vm";

const [bundle, inputs] = process.argv.slice(2);
vm.runInThisContext(fs.readFileSync(bundle, "utf8"), { filename: bundle });
const core = globalThis.moldableCore;
const { snapshot, library, documents } = JSON.parse(fs.readFileSync(inputs, "utf8"));
core.load(JSON.stringify(snapshot));
core.setLibrary(library);
const out = {};
for (const { name, source, state } of documents) {
  try { out[name] = JSON.parse(core.panesJSON(source, JSON.stringify(state || {}))); }
  catch (e) { out[name] = { threw: String(e && e.message || e) }; }
}
// and each view asked for apart ({name, data, state, ref, view, type}: what the server
// answers POST /api/ui-view with), made from its data, under "view:<name>"
for (const { name, data, state, ref, view, type } of JSON.parse(fs.readFileSync(inputs, "utf8")).views || []) {
  try { out["view:" + name] = JSON.parse(core.viewPane(JSON.stringify(data), JSON.stringify(state || {}), ref, view, type || "")); }
  catch (e) { out["view:" + name] = { threw: String(e && e.message || e) }; }
}
process.stdout.write(JSON.stringify(out));
