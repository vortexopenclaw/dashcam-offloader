const assert = require("node:assert/strict");
const test = require("node:test");
const { assertTrustedSender } = require("../src/ipc-security");

test("accepts only the exact bundled renderer URL", () => {
  const expectedURL = "file:///Applications/Dashcam%20Offloader.app/Contents/Resources/app.asar/src/renderer/index.html";
  assert.doesNotThrow(() => assertTrustedSender({ senderFrame: { url: expectedURL } }, expectedURL));
  assert.throws(
    () => assertTrustedSender({ senderFrame: { url: "https://attacker.invalid/" } }, expectedURL),
    /did not come from/
  );
  assert.throws(() => assertTrustedSender({}, expectedURL), /did not come from/);
});

test("accepts the bundled renderer from a path whose characters are encoded differently", () => {
  const expectedURL = "file:///C:/Apps/DASHCA%7E1/app%5B1%5D%5E/index.html";
  const loadedURL = "file:///C:/Apps/DASHCA~1/app[1]^/index.html";
  assert.doesNotThrow(() => assertTrustedSender({ senderFrame: { url: loadedURL } }, expectedURL));
  for (const url of [
    "file:///C:/Apps/DASHCA~1/app[1]^/other.html",
    "file:///C:/Apps/DASHCA~1/app[1]^/index.html?x",
    "file:///C:/Apps/DASHCA~1/app[1]^/index.html#x",
    "file:///C:/Apps/DASHCA~1/app[1]^%2Findex.html",
    "file:///C:/Apps/DASHCA%257E1/app[1]^/index.html",
    "file://server/C:/Apps/DASHCA~1/app[1]^/index.html",
    "https://attacker.invalid/C:/Apps/DASHCA~1/app[1]^/index.html",
    "not a url",
    undefined
  ]) {
    assert.throws(() => assertTrustedSender({ senderFrame: { url } }, expectedURL), /did not come from/, String(url));
  }
  assert.throws(() => assertTrustedSender({ senderFrame: { url: "about:blank" } }, "also not a url"), /did not come from/);
});
