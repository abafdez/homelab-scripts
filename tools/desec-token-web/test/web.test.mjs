// Offline tests for the web page (index.html), run with Node 18+:
//
//   node tools/desec-token-web/test/web.test.mjs          # run the checks
//   node tools/desec-token-web/test/web.test.mjs --fix    # update the CSP hash after editing the script
//
// 1. The Content-Security-Policy must carry the sha256 of the page's script,
//    or the browser refuses to run it (that's what pins the script).
// 2. The page's core (everything but the DOM part) runs here, in a sandbox,
//    against mock_desec.py, a small fake of the deSEC API. Nothing touches
//    the real deSEC. Needs python3 for the mock.
import { readFileSync, writeFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import vm from "node:vm";

const HERE = dirname(fileURLToPath(import.meta.url));
const PAGE = join(HERE, "..", "index.html");
const ADMIN = "ADMINadmin1234567890abcdefgh";
const SCOPED = "SCOPEDscoped34567890abcdefg";
const OTHER = "OTHERother234567890abcdefghi";

let passed = 0, failed = 0;
function check(what, cond, info = "") {
  if (cond) { passed++; console.log(`  ok    ${what}`); }
  else { failed++; console.log(`  FAIL  ${what}${info ? `\n        | ${String(info).slice(0, 400)}` : ""}`); }
}
async function throws(fn, re) {
  try { await fn(); return `no error (expected ${re})`; }
  catch (e) { return re.test(e.message) ? true : e.message; }
}

// --- 1. CSP hash -----------------------------------------------------------------
let html = readFileSync(PAGE, "utf8");
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
const hash = "sha256-" + createHash("sha256").update(script, "utf8").digest("base64");
const cspHash = html.match(/script-src '(sha256-[^']+)'/)?.[1];
if (process.argv.includes("--fix")) {
  html = html.replace(/script-src 'sha256-[^']+'/, `script-src '${hash}'`);
  writeFileSync(PAGE, html);
  console.log(`CSP hash set to ${hash}`);
  process.exit(0);
}
console.log("== the page");
check("CSP pins the script's hash (else: --fix)", cspHash === hash, `CSP has ${cspHash}, script is ${hash}`);
check("only one inline script", (html.match(/<script/g) ?? []).length === 1);
check("connects only to deSEC (and the local mock)", /connect-src https:\/\/desec\.io http:\/\/127\.0\.0\.1:\* http:\/\/localhost:\*;/.test(html));
check("no innerHTML anywhere", !/innerHTML|outerHTML|insertAdjacentHTML|document\.write/.test(script));
check("no storage of secrets", !/localStorage|sessionStorage|document\.cookie|indexedDB/.test(script));

// --- 2. The core, in a sandbox -------------------------------------------------------
const box = { fetch, crypto, setTimeout, clearTimeout, console, URLSearchParams };
vm.createContext(box);
vm.runInContext(script + "\n;globalThis.Core = Core;", box);
const C = box.Core;

let mock = null, base = "";
async function fresh(retryAfter = "1") {
  if (mock) { mock.kill(); await new Promise(r => mock.once("exit", r)); }
  const port = 20000 + Math.floor(Math.random() * 20000);
  mock = spawn("python3", ["-I", join(HERE, "mock_desec.py"), String(port), retryAfter], { stdio: "ignore" });
  base = `http://127.0.0.1:${port}/api/v1`;
  for (let i = 0; i < 50; i++) {
    try { await fetch(`http://127.0.0.1:${port}/`); return; } catch { await new Promise(r => setTimeout(r, 100)); }
  }
  throw new Error("mock didn't start");
}
const waits = [];
const client = () => C.makeClient({ base, onWait: async s => { waits.push(s); } });   // no real waiting
const fast = () => Promise.resolve();
const want = (o = {}) => C.readSettings({ subnets: "", maxAge: "", maxUnused: "", ...o });
const tokenId = async (call, name) => (await call("GET", "/auth/tokens/", ADMIN)).data.find(t => t.name === name)?.id;

try {
  console.log("== rules (no network)");
  const P = (d, s, t, w) => ({ domain: d, subname: s, type: t, perm_write: w });
  const pols = [P(null, null, null, false), P("example.com", null, null, true), P("example.com", "", "NS", false), P(null, null, "A", true)];
  check("matching: domain allowed", C.allowed(pols, "example.com", "www", "TXT") === true);
  check("matching: specific deny wins", C.allowed(pols, "example.com", "", "NS") === false);
  check("matching: type everywhere", C.allowed(pols, "other.org", "x", "A") === true);
  check("matching: default for the rest", C.allowed(pols, "other.org", "x", "TXT") === false);
  check("matching: no policies = everything", C.allowed([], "x.org", "y", "TXT") === true);
  const doms = ["example.com", "sub.example.com", "example.dedyn.io"];
  const a = C.acmeRule("*.example.com", doms);
  check("ACME: wildcard = the domain's record", a.domain === "example.com" && a.subname === "_acme-challenge" && a.type === "TXT");
  check("ACME: longest domain wins", C.acmeRule("host.sub.example.com", doms).subname === "_acme-challenge.host" && C.acmeRule("host.sub.example.com", doms).domain === "sub.example.com");
  check("ACME: prefix typed already", C.acmeRule("_acme-challenge.lab.example.com", doms).subname === "_acme-challenge.lab");
  check("ACME: name outside the account", (await throws(() => C.acmeRule("x.nope.example", doms), /isn't in any domain/)) === true);
  check("dynDNS: A and AAAA at the apex", JSON.stringify(C.dyndnsRules("example.dedyn.io", doms).map(r => [r.subname, r.type])) === '[["","A"],["","AAAA"]]');
  check("custom: * and @", JSON.stringify(C.customRule("*", "@", "a", false, doms)) === JSON.stringify(P(null, "", "A", false)));
  check("custom: */*/* refused", (await throws(() => C.customRule("*", "", "", true, doms), /default rule/)) === true);
  check("custom: unknown domain refused", (await throws(() => C.customRule("nope.org", "", "", true, doms), /not in this deSEC account/)) === true);
  check("custom: bad name refused", (await throws(() => C.customRule("example.com", "bad name", "", true, doms), /not a valid record name/)) === true);
  let rules = C.addRule([], P("example.com", "www", "A", true));
  check("allow and deny of one key refused", (await throws(() => C.addRule(rules, P("example.com", "www", "A", false)), /already an allow rule/)) === true);
  rules = C.addRule(C.addRule(rules, P(null, null, "A", true)), P("example.com", null, null, true));
  check("rules sorted most specific first", rules.map(C.label).join(" ") === "example.com/www/A example.com/*/* */*/A", rules.map(C.label).join(" "));
  check("secret: a UUID is refused", (await throws(() => C.cleanSecret("123e4567-e89b-12d3-a456-426614174000"), /token ID/)) === true);
  check("settings: odd duration refused", (await throws(() => want({ maxAge: "90 days" }), /DD HH:MM:SS/)) === true);
  check("duration: deSEC's format read", C.parseDuration("90 00:00:00") === 90 * 86400 && C.parseDuration("00:30:00") === 1800 && C.parseDuration("1 02:03:04.5") === 93784);
  check("duration: none", C.parseDuration(null) === null && C.parseDuration("") === null);
  check("duration: written as D HH:MM:SS", C.formatDuration(90 * 86400) === "90 00:00:00" && C.formatDuration(1800) === "0 00:30:00");
  check("duration: same value, other spelling, no change", JSON.stringify(C.settingsPatch(
    { allowed_subnets: ["0.0.0.0/0", "::/0"], max_age: "00:30:00", max_unused_period: null },
    want({ maxAge: "0 00:30:00" }))) === "{}");
  check("settings: empty = anywhere", JSON.stringify(want().allowed_subnets) === '["0.0.0.0/0","::/0"]');

  console.log("== connect and read");
  await fresh();
  let call = client();
  check("wrong admin secret", (await throws(() => C.connect(call, OTHER.replace("O", "X")), /doesn't know this secret \(401\)/)) === true);
  check("admin without manage permission", (await throws(() => C.connect(call, SCOPED), /can't manage tokens \(403\)/)) === true);
  const conn = await C.connect(call, ` ${ADMIN}\n`);
  check("connects (whitespace stripped)", conn.secret === ADMIN && conn.tokens.length === 4 && conn.domains.length === 2);
  const names = await C.readNames(call, ADMIN, conn.domains.map(d => d.name));
  check("existing host names found", JSON.stringify(names["acme.example.org"]) === '[{"sub":"nas","addr":true},{"sub":"www","addr":false}]', JSON.stringify(names));

  console.log("== apply and test on an existing token");
  const sid = await tokenId(call, "scoped");
  let { tok, policies } = await C.loadToken(call, ADMIN, sid);
  const log = [];
  const progress = (k, t) => log.push(`${k} ${t}`);
  const acme = [C.acmeRule("host-a.acme.example.org", ["acme.example.org", "example.dedyn.io"])];
  check("plan lists the default and the rule", JSON.stringify(C.plan({ tok, name: "scoped", want: want(), current: policies, rules: acme, defaultWrite: false })) ===
    '["add the default rule: deny everything else","add: allow acme.example.org/_acme-challenge.host-a/TXT"]');
  await C.apply(call, ADMIN, { tok, name: "scoped", want: want(), rules: acme, defaultWrite: false }, progress);
  ({ tok, policies } = await C.loadToken(call, ADMIN, sid));
  check("policies in place", policies.length === 2 && policies.some(C.isDefault));
  log.length = 0;
  await C.apply(call, ADMIN, { tok, name: "scoped", want: want(), rules: acme, defaultWrite: false }, progress);
  check("second apply changes nothing", log.join("|") === "ok settings already as wanted|ok rules already as wanted", log.join("|"));
  const out = [];
  let res = await C.runTest(call, ADMIN, { id: sid, secret: SCOPED, domains: conn.domains, wait: fast }, (k, t) => out.push(`${k} ${t}`));
  check("test passes", res.failed === 0 && res.tested >= 3, out.join("\n"));
  check("  ...the secret is recognised", out.some(l => l.startsWith("ok the secret belongs")));
  check("  ...writes in bulk and deletes", out.some(l => l === "ok may delete them again (acme.example.org)"));
  check("  ...other domain refused", out.some(l => /^ok refused as it should: TXT desec-token-probe-.*example\.dedyn\.io/.test(l)));
  check("  ...waited out a 429", waits.length > 0);
  out.length = 0;
  res = await C.runTest(call, ADMIN, { id: sid, secret: OTHER, domains: conn.domains, wait: fast }, (k, t) => out.push(`${k} ${t}`));
  check("wrong token's secret: test fails", res.failed > 0 && out.some(l => l.startsWith("err NOT refused")), out.join("\n"));
  await C.apply(call, ADMIN, { tok, name: "scoped", want: want({ subnets: "192.0.2.0/24" }), rules: [], defaultWrite: false }, progress);
  ({ tok, policies } = await C.loadToken(call, ADMIN, sid));
  check("removing a rule deletes the policy", policies.length === 1 && policies[0].perm_write === false);
  check("settings changed", JSON.stringify(tok.allowed_subnets) === '["192.0.2.0/24"]');
  const rid = await tokenId(call, "risky");
  const risky = (await C.loadToken(call, ADMIN, rid)).tok;
  check("manage-tokens shows in the plan", C.plan({ tok: risky, name: "risky", want: want(), current: [], rules: [], defaultWrite: false })[0] === "setting perm_manage_tokens: false");

  console.log("== new tokens");
  res = await C.apply(call, ADMIN, { tok: null, name: "caddy", want: want({ auto: true }), rules: acme, defaultWrite: false }, progress);
  check("created, secret returned", typeof res.secret === "string" && res.secret.length > 20);
  ({ policies } = await C.loadToken(call, ADMIN, res.id));
  check("  ...auto policy made the default, rule added", policies.length === 2 && policies.some(p => C.isDefault(p) && !p.perm_write));
  check("auto policy with an allow default refused", (await throws(() => C.apply(call, ADMIN, { tok: null, name: "x", want: want({ auto: true }), rules: [], defaultWrite: true }), /needs the default rule to deny/)) === true);
  // A failure while adding the rules, after the default exists: the token stays, the error carries its secret.
  const failRule = async (m, p, s, b) => (m === "POST" && p.includes("/policies/") && b?.domain ? { status: 500, data: { detail: "boom" } } : call(m, p, s, b));
  let err = null;
  try { await C.apply(failRule, ADMIN, { tok: null, name: "late", want: want(), rules: acme, defaultWrite: false }); } catch (e) { err = e; }
  check("late failure: token kept, secret handed back", err?.secret && err.id && await tokenId(call, "late") === err.id, err?.message);
  // A failure before the default exists: an all-powerful token mustn't stay.
  const failDefault = async (m, p, s, b) => (m === "POST" && p.includes("/policies/") ? { status: 500, data: { detail: "boom" } } : call(m, p, s, b));
  err = null;
  try { await C.apply(failDefault, ADMIN, { tok: null, name: "early", want: want(), rules: acme, defaultWrite: false }); } catch (e) { err = e; }
  const lateId = await tokenId(call, "late");
  await C.deleteToken(call, ADMIN, lateId);
  check("token deleted from the list", !(await tokenId(call, "late")));
  check("early failure: token deleted, no secret", err && !err.secret && /deleted again/.test(err.message) && !(await tokenId(call, "early")), err?.message);

  console.log("== rate limit and revoke");
  await fresh("7200");
  call = client();
  const sid2 = await tokenId(call, "scoped");
  await C.apply(call, ADMIN, { tok: (await C.loadToken(call, ADMIN, sid2)).tok, name: "scoped", want: want(), rules: acme, defaultWrite: false });
  check("long rate limit: stops and says how long", (await throws(() => C.runTest(call, ADMIN, { id: sid2, secret: SCOPED, domains: conn.domains, wait: fast }), /asks to wait 120 min/)) === true);
  await C.revokeAdmin(call, ADMIN);
  check("admin token deleted", (await throws(() => C.connect(call, ADMIN), /401/)) === true);
} finally {
  if (mock) mock.kill();
}
console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
