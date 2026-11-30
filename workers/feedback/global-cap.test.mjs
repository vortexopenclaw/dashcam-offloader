// Global hourly cap, bounded count maps and the stored-record size ceiling.
// Plain `node --test`, in-memory fakes only: no network, no Cloudflare.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import * as feedback from "./worker.js";
import { realisticSubmission, largestAppSubmission } from "./global-cap.fixtures.mjs";

const source = readFileSync(new URL("./worker.js", import.meta.url), "utf8");
const constant = (name) => Function(`return (${new RegExp(`const ${name} = ([^;]+);`).exec(source)[1]})`)();
const GLOBAL_CAP = constant("GLOBAL_RATE_LIMIT_MAX_POSTS");
const MAP_CAP = constant("MAX_COUNT_MAP_ENTRIES");
const RECORD_CAP = constant("MAX_STORED_RECORD_BYTES");
const HOUR = 3600 * 1000;
const START = Date.UTC(2026, 10, 29, 18, 0, 0); // exactly on an hour boundary

// ---- controllable clock and deterministic record ids -------------------------------------
const RealDate = Date;
let nowMs = START;
class FakeDate extends RealDate {
  constructor(...args) { if (args.length) super(...args); else super(nowMs); }
  static now() { return nowMs; }
}
globalThis.Date = FakeDate;
let uuidCounter = 0;
crypto.randomUUID = () => `00000000-0000-4000-8000-${String(++uuidCounter).padStart(12, "0")}`;
function resetWorld(at = START) { nowMs = at; uuidCounter = 0; }

// ---- in-memory fakes ----------------------------------------------------------------------
// KV: records every put with its options. Durable Objects: one instance and one private storage
// per name; the stub turns (url, init) into a Request the way the runtime does; a transaction
// commits only when its callback returns.
function environment(module, extra = {}) {
  const puts = [];
  const objects = new Map();
  const issued = new WeakSet();
  const env = {
    RATE_LIMIT_SALT: "offline-test-salt-not-a-secret-0123456789",
    FEEDBACK_KV: { async put(key, value, options) { puts.push({ key, value, options, argumentCount: arguments.length }); } },
    FEEDBACK_RATE_LIMITER: {
      idFromName(name) { const id = { name: String(name) }; issued.add(id); return id; },
      get(id) {
        assert.ok(issued.has(id), "get() needs an id from idFromName()");
        if (!objects.has(id.name)) {
          let committed = new Map();
          const state = { storage: { async transaction(run) {
            const draft = new Map([...committed].map(([k, v]) => [k, structuredClone(v)]));
            const result = await run({ get: async (k) => draft.get(k), put: async (k, v) => { draft.set(k, structuredClone(v)); } });
            committed = draft;
            return result;
          } } };
          objects.set(id.name, { instance: new module.FeedbackRateLimiter(state), read: () => committed.get("current") });
        }
        const object = objects.get(id.name);
        return { fetch: async (url, init) => object.instance.fetch(new Request(url, init)) };
      },
    },
    ...extra,
  };
  return { env, puts, objects };
}

function post(body, { ip = "203.0.113.7", headers = {} } = {}) {
  const text = typeof body === "string" ? body : JSON.stringify(body);
  return new Request("https://dashcam-offloader-feedback.example/feedback", {
    method: "POST",
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": ip, ...headers },
    body: text,
  });
}

async function snapshot(response) {
  return { status: response.status, headers: [...response.headers].sort(), body: await response.text() };
}

// Sends the same requests through one module in a fresh world; returns responses and KV writes.
async function run(module, requests, extra) {
  resetWorld();
  const world = environment(module, extra);
  const responses = [];
  for (const make of requests) responses.push(await snapshot(await module.default.fetch(make(), world.env)));
  return { responses, puts: world.puts, world };
}

const ipv4 = (n) => `198.${18 + Math.floor(n / 65536)}.${Math.floor(n / 256) % 256}.${n % 256}`;
const small = { kind: "bug", message: "It crashed" };
const bytes = (text) => Buffer.byteLength(text, "utf8");
// The stored format is the pretty-printed record, written with no options (no expiry).
const assertStoredFormat = (put, label = "") => {
  assert.ok(put.value === JSON.stringify(JSON.parse(put.value), null, 2), `${label} stored value is the pretty-printed record`);
  assert.equal(put.argumentCount, 2, `${label} no expiry or other options on the KV write`);
};

// ---- 1. legitimate submissions are still accepted and stored in the same format ----------
test("realistic app submission: accepted, stored once under the dated key in the unchanged format", async () => {
  const requests = [() => post(realisticSubmission())];
  const after = await run(feedback, requests);
  assert.equal(after.responses[0].status, 202);
  assert.equal(after.responses[0].body, JSON.stringify({ ok: true, id: "00000000-0000-4000-8000-000000000001" }));
  assert.equal(after.puts.length, 1);
  assert.equal(after.puts[0].key, "feedback/2026-11-29/00000000-0000-4000-8000-000000000001.json");
  assertStoredFormat(after.puts[0]);
  const record = JSON.parse(after.puts[0].value);
  assert.equal(record.scan.categoryCounts.Driving, 980);
  assert.deepEqual(record.scan.extensionCounts, { mp4: 1270, jpg: 20, txt: 2, log: 16 });
  console.log(`realistic submission: request ${bytes(JSON.stringify(realisticSubmission()))} bytes, stored ${bytes(after.puts[0].value)} bytes`);
});

test("other legitimate shapes are accepted (no scan, null scan, each kind); 64-entry maps are kept whole", async () => {
  const sixtyFour = Object.fromEntries(Array.from({ length: MAP_CAP }, (_, n) => [`mode ${n}`, n % 7]));
  const sixtyFourExt = Object.fromEntries(Array.from({ length: MAP_CAP }, (_, n) => [`e${n}`, n % 5]));
  const bodies = [
    small,
    { kind: "feature", message: "  Please add X  ", contact: " me@example.com ", appVersion: "0.1.44 213 76f37b9", createdAt: "2026-11-29T18:04:11Z", training: null, scan: null },
    { kind: "other", message: "héllo ✓ 日本語" },
    { kind: "training", message: "card", training: { manufacturer: "70mai", model: "X800", channelSetup: "2CH", notes: "" } },
    { kind: "bug", message: "maps at the limit", scan: { categoryCounts: sixtyFour, extensionCounts: sixtyFourExt,
      directorySummaries: [{ path: "DCIM", extensionCounts: sixtyFourExt }], folderSummaries: [{ path: "DCIM", extensionCounts: sixtyFourExt }],
      videoSpecSummaries: [{ timestampSourceCounts: sixtyFour }] } },
  ];
  const requests = bodies.map((body) => () => post(body));
  const after = await run(feedback, requests);
  assert.deepEqual(after.responses.map((r) => r.status), bodies.map(() => 202));
  assert.equal(after.puts.length, bodies.length);
  after.puts.forEach((put, n) => assertStoredFormat(put, `shape ${n}:`));
  assert.deepEqual(after.puts.map((put) => JSON.parse(put.value).kind), bodies.map((body) => body.kind));
  // A map exactly at the limit is returned untouched: same keys, same order, same counts.
  const atLimit = JSON.parse(after.puts[4].value).scan;
  assert.deepEqual(Object.entries(atLimit.categoryCounts), Object.entries(sixtyFour));
  assert.deepEqual(Object.entries(atLimit.extensionCounts), Object.entries(sixtyFourExt));
  assert.deepEqual(Object.entries(atLimit.directorySummaries[0].extensionCounts), Object.entries(sixtyFourExt));
  assert.deepEqual(Object.entries(atLimit.folderSummaries[0].extensionCounts), Object.entries(sixtyFourExt));
  assert.deepEqual(Object.entries(atLimit.videoSpecSummaries[0].timestampSourceCounts), Object.entries(sixtyFour));
});

test("largest reports the app can build are accepted and under the size ceiling", async () => {
  const variants = [
    ["typical names, 4 extensions per folder", { extensionsPerFolder: 4, nameBytes: 30 }],
    ["60-byte names, 12 extensions per folder", {}],
    ["180-byte names, 12 extensions per folder", { extensionsPerFolder: 12, nameBytes: 180 }],
    ["180-byte names, 30 extensions per folder, 8-level folders", { extensionsPerFolder: 30, nameBytes: 180, deepPaths: true }],
  ];
  for (const [label, options] of variants) {
    const body = largestAppSubmission(options);
    const after = await run(feedback, [() => post(body)]);
    assert.equal(after.responses[0].status, 202, label);
    assertStoredFormat(after.puts[0], `${label}:`);
    const record = JSON.parse(after.puts[0].value);
    assert.equal(record.scan.directorySummaries.length, 160);
    assert.equal(record.scan.folderSummaries.length, 80);
    assert.equal(record.scan.videoSpecSummaries.length, 120);
    assert.equal(record.scan.mediaFileSamples.length, 120);
    assert.equal(record.scan.filenameSamples.length, 100);
    assert.equal(record.scan.discovery.observations.length, 128);
    const stored = bytes(after.puts[0].value);
    assert.ok(stored < RECORD_CAP, `${label}: ${stored} >= ${RECORD_CAP}`);
    console.log(`app-limit report (${label}): request ${bytes(JSON.stringify(body))} bytes, stored ${stored} bytes, ceiling ${RECORD_CAP}`);
  }
});

// ---- 2. global hourly cap ------------------------------------------------------------------
test(`global cap: ${GLOBAL_CAP} accepted across distinct addresses, then 429, reset on the next hour`, async () => {
  resetWorld();
  const { env, puts, objects } = environment(feedback);
  for (let n = 0; n < GLOBAL_CAP; n += 1) {
    nowMs = START + n * 1000;
    const response = await feedback.default.fetch(post(small, { ip: ipv4(n) }), env);
    assert.equal(response.status, 202, `submission ${n + 1}`);
  }
  assert.equal(puts.length, GLOBAL_CAP);
  assert.deepEqual(objects.get("global").read(), { windowStart: Math.floor(START / HOUR), count: GLOBAL_CAP });

  nowMs = START + 30 * 60 * 1000;
  const refused = await snapshot(await feedback.default.fetch(post(small, { ip: ipv4(5000) }), env));
  assert.equal(refused.status, 429);
  assert.equal(refused.body, JSON.stringify({ error: "rate_limited" }));
  assert.equal(Object.fromEntries(refused.headers)["retry-after"], "1800");
  assert.equal(puts.length, GLOBAL_CAP, "nothing stored once the global cap is reached");

  // Same shape as the per-client refusal at the same moment (separate world, one address).
  const other = environment(feedback);
  let perClient;
  for (let n = 0; n < 21; n += 1) perClient = await snapshot(await feedback.default.fetch(post(small), other.env));
  assert.equal(perClient.status, 429);
  assert.deepEqual(refused, perClient);

  // Still refused one millisecond before the hour ends, accepted in the next hour.
  nowMs = START + HOUR - 1;
  assert.equal((await feedback.default.fetch(post(small, { ip: ipv4(5001) }), env)).status, 429);
  nowMs = START + HOUR;
  assert.equal((await feedback.default.fetch(post(small, { ip: ipv4(5002) }), env)).status, 202);
  assert.equal(puts.length, GLOBAL_CAP + 1);
  assert.deepEqual(objects.get("global").read(), { windowStart: Math.floor(START / HOUR) + 1, count: 1 });
  assert.equal(objects.size, GLOBAL_CAP + 4, "one limiter per client plus exactly one global instance");
});

test("requests that are not stored do not use the global budget", async () => {
  resetWorld();
  const { env, puts, objects } = environment(feedback);
  const attempts = [
    [post({ kind: "spam", message: "x" }, { ip: ipv4(1) }), 400],
    [post("{not json", { ip: ipv4(2) }), 400],
    [post(small, { ip: ipv4(3), headers: { Origin: "https://evil.example" } }), 403],
    [post({ kind: "bug", message: "x", contact: "c".repeat(241) }, { ip: ipv4(4) }), 400],
  ];
  for (const [request, status] of attempts) assert.equal((await feedback.default.fetch(request, env)).status, status);
  assert.equal(objects.has("global"), false, "global limiter untouched by refused requests");
  assert.equal(puts.length, 0);
  assert.equal((await feedback.default.fetch(post(small, { ip: ipv4(9) }), env)).status, 202);
  assert.equal(objects.get("global").read().count, 1);
});

// ---- 3. per-client limiter unchanged -------------------------------------------------------
test("per-client limit is unchanged: 20 per hour, per address, one IPv6 /64 is one client, hourly reset", async () => {
  const sequence = async (module) => {
    resetWorld();
    const { env, puts, objects } = environment(module);
    const results = [];
    const send = async (ip) => {
      const r = await snapshot(await module.default.fetch(post(small, { ip }), env));
      results.push([ip, r.status, Object.fromEntries(r.headers)["retry-after"] ?? null, r.body]);
    };
    for (let n = 0; n < 25; n += 1) { nowMs = START + n * 60 * 1000; await send("203.0.113.7"); }
    await send("203.0.113.8"); // another client is unaffected
    for (let n = 0; n < 22; n += 1) await send(`2001:db8:1:2::${(n + 1).toString(16)}`); // one IPv6 /64 is one client
    nowMs = START + HOUR + 5;
    await send("203.0.113.7"); // next hour
    const names = [...objects.keys()].filter((name) => name !== "global").sort();
    return { results, stored: puts.map((put) => [put.key, put.value]), names, counters: names.map((name) => objects.get(name).read()) };
  };
  const after = await sequence(feedback);
  assert.deepEqual(after.results.slice(0, 25).map((r) => r[1]), [...Array(20).fill(202), ...Array(5).fill(429)]);
  assert.equal(after.results[20][2], String(3600 - 20 * 60));
  assert.equal(after.results[25][1], 202);
  assert.equal(after.results.slice(26, 48).filter((r) => r[1] === 202).length, 20);
  assert.equal(after.results.at(-1)[1], 202);
  assert.equal(after.stored.length, 42);
  assert.equal(after.names.length, 3);
  assert.ok(after.names.every((name) => /^[0-9a-f]{64}$/.test(name)), "client limiter names are still salted hashes");
});

test("limiter object: no max means 20; the global call uses the global cap; bad max values fall back to 20", async () => {
  const fresh = () => {
    let stored;
    return new feedback.FeedbackRateLimiter({ storage: { transaction: (fn) => fn({ get: async () => stored, put: async (_k, v) => { stored = v; } }) } });
  };
  const allowed = async (limiter, argument) => {
    let n = 0;
    for (let i = 0; i < 200; i += 1) { if ((await (await limiter.fetch(argument)).json()).ok) n += 1; }
    return n;
  };
  resetWorld();
  assert.equal(await allowed(fresh(), new Request("https://rate-limit/check", { method: "POST" })), 20);
  assert.equal(await allowed(fresh(), "https://rate-limit/check"), 20, "string URL, as the project's own test fakes pass it");
  assert.equal(await allowed(fresh(), undefined), 20);
  assert.equal(await allowed(fresh(), new Request(`https://rate-limit/check?max=${GLOBAL_CAP}`, { method: "POST" })), GLOBAL_CAP);
  for (const bad of ["0", "-5", "abc", "1.5", "1e9", ""]) {
    assert.equal(await allowed(fresh(), new Request(`https://rate-limit/check?max=${bad}`, { method: "POST" })), 20, `max=${bad}`);
  }
});

test("limiter still fails closed without a salt or binding", async () => {
  for (const extra of [{ RATE_LIMIT_SALT: "short" }, { RATE_LIMIT_SALT: undefined }, { FEEDBACK_RATE_LIMITER: undefined }]) {
    const after = await run(feedback, [() => post(small)], extra);
    assert.equal(after.responses[0].status, 429);
    assert.equal(after.responses[0].body, JSON.stringify({ error: "rate_limited" }));
    assert.equal(after.puts.length, 0);
  }
});

// ---- 4. count maps are bounded -------------------------------------------------------------
test(`maps with 10,000 attacker keys are cut to ${MAP_CAP}, keeping the largest counts, deterministically`, async () => {
  const order = Array.from({ length: 10000 }, (_, n) => (n * 7919) % 10000); // scrambled, every value once
  assert.equal(new Set(order).size, 10000);
  const words = Object.fromEntries(order.map((n) => [`key ${n}`, n]));
  const exts = Object.fromEntries(order.map((n) => [`x${n}`, n]));
  const wordMaps = ["categoryCounts", "modeCounts", "displayModeCounts", "outputCategoryCounts", "channelCounts", "timestampSourceCounts", "inferredParkingPatternCounts"];
  const extMaps = ["extensionCounts", "mediaExtensionCounts", "unrecognizedExtensionCounts"];
  const half = { categoryCounts: words, extensionCounts: exts, videoSpecSummaries: [{ timestampSourceCounts: words }] };
  const body = { kind: "bug", message: "x", scan: half };
  assert.ok(bytes(JSON.stringify(body)) < 1024 * 1024);

  const after = await run(feedback, [() => post(body)]);
  assert.equal(after.responses[0].status, 202);
  const stored = JSON.parse(after.puts[0].value).scan;
  const wantWords = order.filter((n) => n >= 10000 - MAP_CAP).map((n) => `key ${n}`);
  const wantExts = order.filter((n) => n >= 10000 - MAP_CAP).map((n) => `x${n}`);
  assert.equal(wantWords.length, MAP_CAP);
  assert.deepEqual(Object.keys(stored.categoryCounts), wantWords);
  assert.ok(Object.entries(stored.categoryCounts).every(([key, count]) => key === `key ${count}`));
  assert.deepEqual(Object.keys(stored.extensionCounts), wantExts);
  assert.deepEqual(Object.keys(stored.videoSpecSummaries[0].timestampSourceCounts), wantWords);
  console.log(`10,000-key maps: request ${bytes(JSON.stringify(body))} bytes, stored ${bytes(after.puts[0].value)} bytes`);

  const again = await run(feedback, [() => post(body)]);
  assert.ok(again.puts[0].value === after.puts[0].value, "same input gives the same record");

  // Every map field, called directly (ten 10,000-key maps do not fit in one 1 MiB request).
  const all = feedback.sanitizeScan({ ...Object.fromEntries(wordMaps.map((name) => [name, words])), ...Object.fromEntries(extMaps.map((name) => [name, exts])) });
  for (const name of wordMaps) assert.deepEqual(Object.keys(all[name]), wantWords, name);
  for (const name of extMaps) assert.deepEqual(Object.keys(all[name]), wantExts, name);
});

test("map bounding: nested summaries, ties, merged extension keys and key length", () => {
  const many = Object.fromEntries(Array.from({ length: 500 }, (_, n) => [`e${n}`, 1]));
  const scan = feedback.sanitizeScan({
    directorySummaries: [{ path: "DCIM", extensionCounts: many }],
    folderSummaries: [{ path: "DCIM", extensionCounts: many }],
    extensionCounts: { ...Object.fromEntries(Array.from({ length: 100 }, (_, n) => [`f${n}`, 5])), MP4: 3, mp4: 4 },
    categoryCounts: { ["k".repeat(500)]: 1, [`${"k".repeat(64)}zzz`]: 2 },
  });
  // All counts equal: the first 64 keys in order are kept.
  const first = Array.from({ length: MAP_CAP }, (_, n) => `e${n}`);
  assert.deepEqual(Object.keys(scan.directorySummaries[0].extensionCounts), first);
  assert.deepEqual(Object.keys(scan.folderSummaries[0].extensionCounts), first);
  // MP4 + mp4 merge to 7 before the cut, so the merged key outranks the 5s.
  assert.equal(Object.keys(scan.extensionCounts).length, MAP_CAP);
  assert.equal(scan.extensionCounts.mp4, 7);
  // Key length was already bounded before the map cap: 64 characters, 10 for extensions.
  assert.deepEqual(Object.keys(scan.categoryCounts), ["k".repeat(64)]);
  assert.deepEqual(feedback.sanitizeScan({ categoryCounts: { ["k".repeat(500)]: 1 } }).categoryCounts, { ["k".repeat(64)]: 1 });
  assert.deepEqual(feedback.sanitizeScan({ extensionCounts: { abcdefghijk: 1, abcdefghij: 2 } }).extensionCounts, { abcdefghij: 2 });
  // Odd counts do not break the ordering.
  const odd = feedback.sanitizeScan({ categoryCounts: { ...Object.fromEntries(Array.from({ length: 70 }, (_, n) => [`n${n}`, -n])), big: 1e308, text: "7" } }).categoryCounts;
  assert.equal(Object.keys(odd).length, MAP_CAP);
  assert.equal(odd.big, 1e308);
  assert.equal(odd.n1, -1);
  assert.equal("n69" in odd, false);
});

// ---- 5. oversized records ------------------------------------------------------------------
test("a record over the ceiling is refused with 413 and nothing is written", async () => {
  // Within the 1 MiB request limit and every per-field limit, yet large once stored:
  // 160 + 160 summaries each carrying a full 64-entry map with long numbers.
  const map = Object.fromEntries(Array.from({ length: MAP_CAP }, (_, n) => [`a${n}`, 1e15 + n]));
  const body = { kind: "bug", message: "x", scan: {
    directorySummaries: Array.from({ length: 160 }, (_, n) => ({ path: `DCIM/folder-${n + 1}`, extensionCounts: map })),
    folderSummaries: Array.from({ length: 160 }, (_, n) => ({ path: `DCIM/folder-${n + 1}`, extensionCounts: map })),
  } };
  const requestBytes = bytes(JSON.stringify(body));
  assert.ok(requestBytes < 1024 * 1024, `request ${requestBytes}`);

  const storedBytes = bytes(JSON.stringify({ scan: feedback.sanitizeScan(body.scan) }, null, 2));
  assert.ok(storedBytes > RECORD_CAP, `sanitized scan alone is ${storedBytes} bytes`);

  const after = await run(feedback, [() => post(body), () => post(small)]);
  assert.equal(after.responses[0].status, 413);
  assert.equal(after.responses[0].body, JSON.stringify({ error: "payload_too_large" }));
  assert.equal(after.responses[1].status, 202);
  assert.equal(after.world.objects.get("global").read().count, 1, "only the small submission used the global budget");
  assert.equal(after.puts.length, 1, "only the small submission was written");
  assert.equal(JSON.parse(after.puts[0].value).message, "It crashed");
  console.log(`oversized record: request ${requestBytes} bytes, about ${storedBytes} bytes once stored, refused (ceiling ${RECORD_CAP})`);

  // Same refusal shape as the existing oversized-request refusal.
  const tooBig = await run(feedback, [() => post("x".repeat(1024 * 1024 + 1))]);
  assert.deepEqual(after.responses[0], tooBig.responses[0]);

  // Alone, with no other request: KV is never called.
  const alone = await run(feedback, [() => post(body)]);
  assert.equal(alone.responses[0].status, 413);
  assert.equal(alone.puts.length, 0);
  assert.equal(alone.world.objects.has("global"), false);
});

test("ceiling counts stored UTF-8 bytes; the existing 1 MiB request limit is unchanged", async () => {
  const request = () => post(`{"kind":"bug","message":"x","pad":"${"p".repeat(1024 * 1024)}"}`);
  const after = await run(feedback, [request]);
  assert.equal(after.responses[0].status, 413);
  assert.equal(after.responses[0].body, JSON.stringify({ error: "payload_too_large" }));
  assert.equal(after.puts.length, 0);
  assert.equal(after.world.objects.has("global"), false, "an oversized request does not use the global budget");
  // 12,000 three-byte characters in the message is a legitimate report and is stored.
  const wide = await run(feedback, [() => post({ ...largestAppSubmission({ extensionsPerFolder: 12, nameBytes: 180 }), message: "語".repeat(12000) })]);
  assert.equal(wide.responses[0].status, 202);
  assert.ok(bytes(wide.puts[0].value) < RECORD_CAP);
  console.log(`app-limit report with a 12,000-character CJK message: stored ${bytes(wide.puts[0].value)} bytes`);
});

// ---- 6. everything else unchanged ----------------------------------------------------------
test("browser-origin refusal is unchanged and touches neither limiter nor storage", async () => {
  const requests = [
    () => post(small, { headers: { Origin: "https://evil.example" } }),
    () => post(small, { headers: { Origin: "null" } }),
    () => post(realisticSubmission(), { headers: { Origin: "https://www.vortexradar.com" } }),
  ];
  const after = await run(feedback, requests);
  assert.deepEqual(after.responses.map((r) => [r.status, r.body]), requests.map(() => [403, JSON.stringify({ error: "forbidden_origin" })]));
  assert.equal(after.puts.length, 0);
  assert.equal(after.world.objects.size, 0);

  const allow = { ALLOWED_ORIGINS: "https://ok.example" };
  const allowedAfter = await run(feedback, [() => post(small, { headers: { Origin: "https://ok.example" } })], allow);
  assert.equal(allowedAfter.responses[0].status, 202);
  assert.equal(allowedAfter.puts.length, 1);
  assert.equal(allowedAfter.world.objects.get("global").read().count, 1);
});

test("other routes, validation errors and missing storage keep their answers and never reach the global limiter", async () => {
  const url = "https://dashcam-offloader-feedback.example";
  const requests = [
    () => new Request(`${url}/.well-known/security.txt`),
    () => new Request(`${url}/.well-known/security.txt`, { method: "HEAD" }),
    () => new Request(`${url}/feedback`, { method: "OPTIONS" }),
    () => new Request(`${url}/feedback`),
    () => new Request(`${url}/other`, { method: "POST", body: "{}" }),
    () => post("[]"),
    () => post({ kind: "bug", message: "" }),
    () => post({ kind: "bug", message: "m".repeat(12001) }),
    () => post({ kind: "training", message: "card" }),
    () => post({ kind: "bug", message: "x", scan: [] }),
    () => post({ kind: "bug", message: "x", scan: { discovery: { version: 2 } } }),
    () => post({ kind: "bug", message: "x", scan: { sampleRelativePaths: Array(81).fill("a") } }),
    () => post(small, { headers: { "Content-Length": "9999999" } }),
  ];
  const after = await run(feedback, requests);
  assert.deepEqual(after.responses.map((r) => r.status), [200, 200, 204, 405, 404, 400, 400, 400, 400, 400, 400, 400, 413]);
  assert.equal(after.puts.length, 0);
  assert.equal(after.world.objects.has("global"), false);

  const noStore = { FEEDBACK_KV: undefined };
  const b = await run(feedback, [() => post(small)], noStore);
  assert.equal(b.responses[0].status, 503);
  assert.equal(b.responses[0].body, JSON.stringify({ error: "storage_not_configured" }));
  assert.equal(b.world.objects.has("global"), false);
});

