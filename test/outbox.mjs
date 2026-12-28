// A port's part in writes, played against the core as JavaScriptCore would run it: one
// script, no modules, no page. The port here does only what a port may — it holds the
// outbox, keeps what it is told to keep (a string: its "disk"), makes each write's id,
// carries the requests it is told to and hands back what came — and a server stands
// beside it: one value an object's attribute, compared before it is set, a record of
// what it answered each Write-Id, and the device's pairing — named on every answer while
// there is one (Write-Pairing), a write that names another than the one in force refused.
// The port hands each answer's name to the core as it is, and each write's answer back
// with the request's "under". Where the core says to ask first (the device cannot name
// its pairing), the port carries that read and hands back its status and the name.
//
// Given a file of inputs ({snapshot, library, holds, script}: the copy, the components,
// what the server holds — {"<object> <attribute>": value} — and the steps), run the
// script's steps in order and print what each said, as JSON. A step is one of
//
//   {do: "run", effect: [...], id}   an effect a command handed back: outboxEffect, then
//                                    outboxStep with the id the port made for it
//   {do: "offline"} {do: "online"}   the server away, and back: back, the port asks to send
//   {do: "retry"}                    the port asks to send again (its backoff ran out)
//   {do: "lose", answers: n}         the next n requests are handled; their answers are lost
//   {do: "drop", requests: n}        the next n requests never arrive
//   {do: "again"}                    the last answer the server gave arrives once more
//   {do: "kill"}                     the app is killed: a new core, the copy loaded, the
//                                    outbox taken up from what was kept
//   {do: "elsewhere", object, attr, value}   someone else changes what the server holds
//   {do: "revoke"} {do: "pair"}      the device's pairing ended; paired again (a new token:
//                                    another name, which the pairing's own answer says —
//                                    or, with unnamed, does not: the device knows only
//                                    that it was paired again)
//   {do: "modify"}                   the operator changed what the device may do: another
//                                    token and name, and the device took no part
//   {do: "hold", what, waited}       the next request is slow: it stays in the network
//                                    ("request"), or is handled and its answer does
//                                    ("answer"); the port gives up on it meanwhile, or
//                                    (waited) goes on waiting for it
//   {do: "arrive"}                   the oldest thing held in the network arrives: a
//                                    request at the server (its answer comes back at
//                                    once), an answer at the device
//   {do: "panes", source, state}     a document drawn: its pane tree
//   {do: "accept", command, supplied, source, ui, specs}   the sheet a command asks in
//   {do: "applies", source}          which of a document's commands that say when they
//                                    apply do now (applicable's "commands")
//   {do: "copy"}                     the copy as the core would write it (syncSnapshot)
//   {do: "refreshed", behind}        the copy was brought to the server's graph, which has
//                                    what was settled (behind: is not built since)
//
//   node test/outbox.mjs BUNDLE INPUTS.json
import fs from "node:fs";
import vm from "node:vm";

const [bundle, inputs] = process.argv.slice(2);
const { snapshot, library, script, holds } = JSON.parse(fs.readFileSync(inputs, "utf8"));
const code = fs.readFileSync(bundle, "utf8");

// ---- the port: what it holds
let held = null;      // the outbox, in memory
let disk = null;      // what it was told to keep, as it is on disk (text)
let core = null;
let said = [];        // what was said to the person
let note = null;
const sent = [];      // every request that left the device
const asks = [];      // every read made only for the pairing's name

// ---- the server
const server = { values: { ...(holds || {}) }, record: {}, applied: {}, notes: [], paired: true, pairings: 1, lastAnswer: null };
let up = true, lose = 0, drop = 0, hold = null, waited = false;
const late = [];      // what is slow in the network: [{request}] or [{answer}]

// the name of the pairing in force, or undefined: what every answer to a paired device says
const pairing = () => (server.paired ? "pairing-" + server.pairings : undefined);

function handle(req) {
  const id = req.headers["Write-Id"], named = req.headers["Write-Pairing"];
  const answer = (status, outcome, body) => ({ id, under: req.under, status, outcome, pairing: pairing(), body });
  // (authority first: nothing is looked up or recorded for a pairing that has ended, or
  // for a write that names another than the one in force)
  if (!server.paired) return answer(401, "refused", { error: "this device is no longer paired" });
  if (named !== undefined && named !== pairing()) return answer(401, "refused", { error: "this was written under a pairing this device no longer has" });
  if (server.record[id]) {
    const was = server.record[id];
    return answer(was.outcome === "applied" ? 200 : 409, was.outcome, { ...was.body, again: true });
  }
  let outcome = "applied", body = { ok: true };
  if (req.path === "/api/change") {
    const scope = req.headers["Moldable-Scope"], { attr, old, new: to } = req.body;
    const key = scope + " " + attr, holds = key in server.values ? server.values[key] : null;
    if (holds === old) server.values[key] = to;
    else { outcome = "conflict"; body = { error: `${scope}'s ${attr} is ${JSON.stringify(holds)}, not ${JSON.stringify(old)}`, current: holds }; }
  } else if (req.path === "/api/refuse") {
    return answer(400, "refused", { error: "no such thing can be written" });
  } else {
    server.notes.push({ path: req.path, body: req.body });
  }
  if (outcome === "applied") server.applied[id] = (server.applied[id] || 0) + 1;
  server.record[id] = { outcome, body };
  return answer(outcome === "applied" ? 200 : 409, outcome, body);
}

// ---- the port: what it does
function start() {
  const context = vm.createContext({ moldableHost: {
    outbox: () => (held === null ? null : JSON.stringify(held)),
    version: () => "v1",
  } });
  context.globalThis = context;
  vm.runInContext(code, context, { filename: bundle });
  core = context.moldableCore;
  core.load(JSON.stringify(snapshot));
  // (an object of this realm is not one of the core's: the library is read there)
  context.library = JSON.stringify(library);
  vm.runInContext("moldableCore.setLibrary(JSON.parse(library))", context);
  held = null;
  const first = disk === null;
  const log = step({ op: "load", kept: first ? null : JSON.parse(disk), c: "c1" });
  // (a device new here has caught up once before it writes: that answer named its pairing)
  return first ? [...log, ...heard()] : log;
}

// the pairing the device is on, by the outbox's count: noted as a request is made, and
// handed back with its answer
const on = () => (held && held.pairing) || 0;

// what an answer other than a write's said of the pairing in force, handed on as it is,
// with the pairing its request was made under
function heard() { return step({ op: "paired", name: pairing() ?? null, under: on() }); }

// reads whose answers are slow: [{name under}], answered as they were asked
const reads = [];

function step(s) {
  const out = JSON.parse(core.outboxStep(held === null ? null : JSON.stringify(held), JSON.stringify(s)));
  held = out.state;
  // (kept before anything else is done with the step)
  if ("keep" in out) disk = JSON.stringify(out.keep);
  if (out.tell) said.push(out.tell);
  note = out.note || null;
  const log = [{ op: s.op, did: out.did, id: out.id, why: out.why, holds: out.holds, refresh: out.refresh, again: out.again }];
  if (out.send) log.push(...carry(out.send));
  if (out.ask) log.push(...ask(out.ask));
  return log;
}

// the read the core asks for where it cannot name the pairing: carried, its body dropped
function ask(req) {
  asks.push({ method: req.method, path: req.path, under: req.under });
  if (!up) return step({ op: "asked", under: req.under, error: "This device is offline." });
  if (!server.paired) return step({ op: "asked", under: req.under, status: 403, body: { error: "this device is not paired with this server" } });
  return step({ op: "asked", under: req.under, status: 200, pairing: pairing() });
}

function carry(req) {
  sent.push({ id: req.id, method: req.method, path: req.path, headers: req.headers, body: req.body });
  const none = (error) => step({ op: "answer", id: req.id, under: req.under, error });
  if (!up) return none("This device is offline.");
  if (drop > 0) { drop--; return none("The request timed out."); }
  const slow = (what) => { hold = null; late.push(what); return waited ? [] : none("The request timed out."); };
  if (hold === "request") return slow({ request: req });
  const answer = handle(req);
  server.lastAnswer = answer;
  if (hold === "answer") return slow({ answer });
  if (lose > 0) { lose--; return none("The request timed out."); }
  return step({ op: "answer", ...answer });
}

function arrive() {
  const { request, answer } = late.shift();
  if (request) server.lastAnswer = handle(request);
  return step({ op: "answer", ...(answer || server.lastAnswer) });
}

const results = [];
start();
for (const s of script) {
  let out;
  try {
    switch (s.do) {
      case "run": {
        const effect = JSON.parse(core.outboxEffect(JSON.stringify(s.effect)));
        if (effect === null) out = { effect: null };
        else if (effect.lacks) out = { lacks: effect.lacks };
        else out = { log: step({ ...effect.step, id: s.id }) };
        break;
      }
      case "offline": up = false; out = {}; break;
      case "online": up = true; out = { log: step({ op: "send" }) }; break;
      case "retry": out = { log: step({ op: "send" }) }; break;
      case "lose": lose = s.answers; out = {}; break;
      case "drop": drop = s.requests; out = {}; break;
      case "again": out = { log: step({ op: "answer", ...server.lastAnswer }) }; break;
      case "kill": out = { log: start() }; break;
      case "elsewhere": server.values[s.object + " " + s.attr] = s.value; out = {}; break;
      case "revoke": server.paired = false; out = {}; break;
      case "pair": server.paired = true; server.pairings++; out = { log: s.unnamed ? step({ op: "paired" }) : heard() }; break;
      case "modify": server.pairings++; out = {}; break;
      // a read (a catching up, a page): answered now, its answer slow to arrive
      case "read": reads.push({ name: pairing() ?? null, under: on() }); out = {}; break;
      case "answered": out = { log: step({ op: "paired", ...reads.shift() }) }; break;
      case "hear": out = { log: heard() }; break;
      case "hold": hold = s.what; waited = !!s.waited; out = {}; break;
      case "arrive": out = { log: arrive() }; break;
      case "panes": out = { panes: JSON.parse(core.panesJSON(s.source, JSON.stringify(s.state || {}))) }; break;
      case "accept": out = { sheet: JSON.parse(core.acceptPanes(s.command, JSON.stringify(s.supplied || {}), JSON.stringify(s.specs || []), s.doc || "", s.source || "", s.ui || "")) }; break;
      case "applies": out = { applies: JSON.parse(core.applicable(s.source, "[]", "{}")).commands || {} }; break;
      case "copy": out = { copy: JSON.parse(core.syncSnapshot()) }; break;
      case "refreshed": out = { log: step({ op: "refreshed", ids: s.behind ? [] : (held.settled || []).map((w) => w.id) }) }; break;
      default: out = { threw: "no such step: " + s.do };
    }
  } catch (e) { out = { threw: String((e && e.stack) || e) }; }
  results.push({ ...out, held: JSON.parse(JSON.stringify(held)), disk: disk === null ? null : JSON.parse(disk), note, said: [...said], applied: { ...server.applied } });
}
process.stdout.write(JSON.stringify({ results, sent, asks, server: { values: server.values, applied: server.applied, notes: server.notes, record: server.record } }));
