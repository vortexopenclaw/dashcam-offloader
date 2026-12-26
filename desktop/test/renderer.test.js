const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

// Runs the real renderer script against a minimal page and a scripted bridge.
function loadRenderer(offloader) {
  const createElement = () => ({
    textContent: "",
    className: "",
    disabled: false,
    children: [],
    listeners: {},
    addEventListener(name, handler) { this.listeners[name] = handler; },
    replaceChildren(...children) { this.children = children; }
  });
  const nodes = new Map();
  const node = (id) => {
    if (!nodes.has(id)) nodes.set(id, createElement());
    return nodes.get(id);
  };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, "../src/renderer/renderer.js"), "utf8"), {
    document: { getElementById: node, createElement },
    window: { offloader: { onCopyProgress() {}, ...offloader } }
  });
  return { node, click: (id) => node(id).listeners.click() };
}

const clip = (relativePath) => ({ relativePath, filename: relativePath, bytes: 1, kind: "Video" });
const settle = () => new Promise((resolve) => setImmediate(resolve));

for (const outcome of ["finishes", "fails"]) {
  test(`a slower earlier scan that ${outcome} cannot replace the newer source's list`, async () => {
    const scans = {};
    const tokens = ["A", "B"];
    const { node, click } = loadRenderer({
      chooseSourceFolder: async () => { const token = tokens.shift(); return { token, displayName: token }; },
      chooseDestinationFolder: async () => ({ token: "D", displayName: "D" }),
      scanSource: (token) => new Promise((resolve, reject) => { scans[token] = { resolve, reject }; })
    });
    await click("destination-button");
    const first = click("source-button");
    await settle();
    const second = click("source-button");
    await settle();
    scans.B.resolve({ media: [clip("b.mp4")], unreadable: [] });
    await second;
    const status = node("status").textContent;
    if (outcome === "finishes") scans.A.resolve({ media: [clip("a1.mp4"), clip("a2.mp4")], unreadable: [] });
    else scans.A.reject(new Error("card A was removed"));
    await first;
    assert.equal(node("items").children.length, 1);
    assert.match(node("items").children[0].textContent, /b\.mp4/);
    assert.equal(node("status").textContent, status);
    assert.equal(node("download-button").disabled, false);
  });
}

test("choosing a new source clears the old list and disables download until it is scanned", async () => {
  let finishScan;
  const { node, click } = loadRenderer({
    chooseSourceFolder: async () => ({ token: "A", displayName: "A" }),
    chooseDestinationFolder: async () => ({ token: "D", displayName: "D" }),
    scanSource: () => new Promise((resolve) => { finishScan = resolve; })
  });
  await click("destination-button");
  for (let round = 0; round < 2; round += 1) {
    const pending = click("source-button");
    await settle();
    assert.equal(node("items").children.length, 0);
    assert.equal(node("download-button").disabled, true);
    finishScan({ media: [clip("a.mp4")], unreadable: [] });
    await pending;
    assert.equal(node("download-button").disabled, false);
  }
});

test("folders that could not be read are shown as an incomplete list", async () => {
  const { node, click } = loadRenderer({
    chooseSourceFolder: async () => ({ token: "A", displayName: "A" }),
    scanSource: async () => ({ media: [clip("a.mp4")], unreadable: ["Locked"] })
  });
  await click("source-button");
  assert.match(node("status").textContent, /incomplete.*Locked/);
  assert.equal(node("status").className, "warning");
  assert.equal(node("items").children.length, 1);
});
