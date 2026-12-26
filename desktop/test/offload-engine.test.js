const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const os = require("node:os");
const path = require("node:path");
const test = require("node:test");
const { executeCopy, planCopy, scanSource } = require("../src/offload-engine");

async function fixture() {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), "dashcam-offloader-"));
  const source = path.join(root, "source");
  const destination = path.join(root, "destination");
  await fs.mkdir(path.join(source, "Record"), { recursive: true });
  await fs.mkdir(path.join(source, "Event"), { recursive: true });
  await fs.writeFile(path.join(source, "Record", "front.mp4"), "front-video");
  await fs.writeFile(path.join(source, "Event", "front.mp4"), "event-video");
  await fs.writeFile(path.join(source, "Record", "notes.txt"), "do not copy");
  await fs.writeFile(path.join(source, ".hidden.mp4"), "do not copy");
  return { root, source, destination };
}

test("scans only eligible visible media", async (t) => {
  const { root, source } = await fixture();
  t.after(() => fs.rm(root, { recursive: true, force: true }));
  const media = await scanSource(source);
  assert.equal(media.length, 2);
  assert.deepEqual(media.map((item) => item.relativePath), [path.join("Event", "front.mp4"), path.join("Record", "front.mp4")]);
});

test("rejects a destination inside the source", async (t) => {
  const { root, source } = await fixture();
  t.after(() => fs.rm(root, { recursive: true, force: true }));
  const media = await scanSource(source);
  assert.throws(() => planCopy(source, path.join(source, "downloads"), media), /outside the source/);
});

test("rejects a renderer-forged source outside the approved root", async (t) => {
  const { root, source, destination } = await fixture();
  t.after(() => fs.rm(root, { recursive: true, force: true }));
  const media = await scanSource(source);
  media[0].sourcePath = path.join(root, "not-approved.mp4");
  assert.throws(() => planCopy(source, destination, media), /outside the approved source/);
});

test("copies, verifies, skips identical files, and preserves conflicts", async (t) => {
  const { root, source, destination } = await fixture();
  t.after(() => fs.rm(root, { recursive: true, force: true }));
  const media = await scanSource(source);
  const plan = planCopy(source, destination, media);
  assert.equal((await executeCopy(plan)).copied, 2);
  assert.equal((await executeCopy(plan)).skipped, 2);
  await fs.writeFile(plan[0].destinationPath, "not-the-source");
  const result = await executeCopy(plan);
  assert.equal(result.copied, 0);
  assert.equal(result.conflicts.length, 1);
  assert.equal(await fs.readFile(plan[0].destinationPath, "utf8"), "not-the-source");
});

// Permission bits do not stop root or Windows, so those runs cannot make a file unreadable.
const permissionTest = process.platform === "win32" || process.getuid?.() === 0 ? test.skip : test;

permissionTest("one unreadable clip does not stop the remaining copies", async (t) => {
  const { root, source, destination } = await fixture();
  t.after(() => fs.rm(root, { recursive: true, force: true }));
  const plan = planCopy(source, destination, await scanSource(source));
  await fs.chmod(path.join(source, "Event", "front.mp4"), 0o000);
  const result = await executeCopy(plan);
  assert.equal(result.copied, 1);
  assert.deepEqual(result.conflicts.map((item) => [item.relativePath, item.reason]),
    [[path.join("Event", "front.mp4"), "The source file could not be read and was not copied."]]);
  assert.deepEqual(await fs.readdir(path.join(destination, "Event")), []);
});

permissionTest("a destination that cannot be written still ends the copy", async (t) => {
  const { root, source, destination } = await fixture();
  t.after(async () => {
    await fs.chmod(path.join(destination, "Event"), 0o755);
    await fs.rm(root, { recursive: true, force: true });
  });
  const plan = planCopy(source, destination, await scanSource(source));
  await fs.mkdir(path.join(destination, "Event"), { recursive: true });
  await fs.chmod(path.join(destination, "Event"), 0o555);
  await assert.rejects(() => executeCopy(plan), { code: "EACCES" });
});

permissionTest("an unreadable folder is reported without stopping the scan", async (t) => {
  const { root, source } = await fixture();
  const locked = path.join(source, "Locked");
  await fs.mkdir(locked);
  await fs.chmod(locked, 0o000);
  t.after(async () => {
    await fs.chmod(source, 0o755);
    await fs.chmod(locked, 0o755);
    await fs.rm(root, { recursive: true, force: true });
  });
  const unreadable = [];
  const media = await scanSource(source, (relativePath) => unreadable.push(relativePath));
  assert.equal(media.length, 2);
  assert.deepEqual(unreadable, ["Locked"]);
  await fs.chmod(source, 0o000);
  await assert.rejects(() => scanSource(source), { code: "EACCES" });
});

test("skips the Windows recycle bin and lost+found", async (t) => {
  const { root, source } = await fixture();
  t.after(() => fs.rm(root, { recursive: true, force: true }));
  for (const folder of ["$RECYCLE.BIN", "lost+found"]) {
    await fs.mkdir(path.join(source, folder));
    await fs.writeFile(path.join(source, folder, "$RABC.mp4"), "deleted");
  }
  assert.equal((await scanSource(source)).length, 2);
});

test("copies keep the source modification time", async (t) => {
  const { root, source, destination } = await fixture();
  t.after(() => fs.rm(root, { recursive: true, force: true }));
  const recorded = new Date("2020-01-01T12:00:00Z");
  await fs.utimes(path.join(source, "Record", "front.mp4"), recorded, recorded);
  await executeCopy(planCopy(source, destination, await scanSource(source)));
  assert.equal((await fs.stat(path.join(destination, "Record", "front.mp4"))).mtime.getTime(), recorded.getTime());
});
