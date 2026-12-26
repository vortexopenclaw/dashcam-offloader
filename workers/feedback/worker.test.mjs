import { test } from "node:test";
import assert from "node:assert/strict";
import worker, { FeedbackRateLimiter } from "./worker.js";
import {
  validateFeedback,
  sanitizeFeedback,
  sanitizeScan,
  sanitizePath,
  safePathList,
  isSensitiveSettingPair,
  isSafeSettingPair,
  clientFingerprint,
} from "./worker.js";

test("validateFeedback rejects invalid kinds and empty messages", () => {
  assert.equal(validateFeedback(null).ok, false);
  assert.equal(validateFeedback({ kind: "spam", message: "hi" }).ok, false);
  assert.equal(validateFeedback({ kind: "bug", message: "   " }).ok, false);
  assert.equal(validateFeedback({ kind: "bug", message: "" }).ok, false);
  assert.equal(validateFeedback({ kind: "bug", message: "x".repeat(12001) }).ok, false);
  assert.equal(validateFeedback({ kind: "bug", message: "It crashed" }).ok, true);
});

test("validateFeedback requires complete training fields", () => {
  assert.equal(validateFeedback({ kind: "training", message: "card" }).ok, false);
  assert.equal(
    validateFeedback({ kind: "training", message: "card", training: { manufacturer: "70mai", model: "", channelSetup: "2CH" } }).ok,
    false
  );
  assert.equal(
    validateFeedback({ kind: "training", message: "card", training: { manufacturer: "70mai", model: "X800", channelSetup: "2CH front/rear" } }).ok,
    true
  );
});

test("sensitive setting pairs are detected", () => {
  assert.equal(isSensitiveSettingPair("wifi_ssid", ""), true);
  assert.equal(isSensitiveSettingPair("password", ""), true);
  assert.equal(isSensitiveSettingPair("plate_number", ""), true);
  assert.equal(isSensitiveSettingPair("serial", ""), true);
  assert.equal(isSensitiveSettingPair("gps", "47.61234"), true, "coordinate-like value must be sensitive");
  assert.equal(isSensitiveSettingPair("resolution", "3840x2160"), false);
  assert.equal(isSafeSettingPair("resolution", "3840x2160"), true);
  assert.equal(isSafeSettingPair("randomkey", "value"), false, "non-useful keys are dropped");
});

test("sanitizePath drops sensitive path segments", () => {
  assert.equal(sanitizePath("DCIM/wifi_backup/GH010001.MP4"), "DCIM/GH010001.MP4");
  assert.equal(sanitizePath("Normal/NO20260612-120000F.MP4"), "Normal/NO20260612-120000F.MP4");
});

test("safePathList drops entries containing coordinates", () => {
  const result = safePathList(["Movie/47.61234_-122.12345.mp4", "Movie/clip1.mp4"], 10);
  assert.deepEqual(result, ["Movie/clip1.mp4"]);
});

test("sanitizeScan strips unsafe setting values and keeps safe ones", () => {
  const scan = sanitizeScan({
    volumeName: "70MAI_X800",
    settingSnapshots: [
      {
        relativePath: "CONFIG/settings.ini",
        keys: ["model", "wifi_ssid"],
        safeValues: {
          model: "X800",
          resolution: "2160p",
          wifi_password: "hunter2",
          latitude: "47.61234",
        },
      },
    ],
  });
  assert.equal(scan.settingSnapshots.length, 1);
  const snapshot = scan.settingSnapshots[0];
  assert.deepEqual(Object.keys(snapshot.safeValues).sort(), ["model", "resolution"]);
  assert.deepEqual(snapshot.keys, ["model"]);
  assert.equal("volumeName" in scan, false);
  assert.equal("sampleRelativePaths" in scan, false);
  assert.deepEqual(scan.filenameSamples, []);
});

test("sanitizeScan keeps only exact setting keys", () => {
  const scan = sanitizeScan({
    settingSnapshots: [{
      relativePath: "",
      keys: ["device_id", "resolution"],
      safeValues: {
        device_id: "A1B2C3D4",
        "device-id": "A1B2C3D4",
        DeviceSN: "A1B2C3D4",
        DeviceName: "Jane's camera",
        camera_owner: "Jane",
        "Parking Mode": "motion",
        fw_version: "1.2.3",
        resolution: "3840x2160",
      },
    }],
  });
  const snapshot = scan.settingSnapshots[0];
  assert.deepEqual(Object.keys(snapshot.safeValues).sort(), ["Parking Mode", "fw_version", "resolution"]);
  assert.deepEqual(snapshot.keys, ["resolution"]);
});

test("sanitizeScan drops private paths, filenames, timestamps, evidence, and diagnostics", () => {
  const scan = sanitizeScan({
    volumeName: "Personal NAS",
    identifiedCamera: {
      manufacturer: "Example",
      model: "Camera",
      evidence: ["/Users/example-user/Vacation/secret.mp4"],
      isSupported: true,
    },
    candidates: [{
      profileID: "example-camera",
      profileName: "Example Camera",
      score: 90,
      confidence: "high",
      evidence: ["Family Trip/secret.mp4"],
    }],
    scanDiagnostics: [{
      stage: "detection",
      profileID: "example-camera",
      profileName: "Example Camera",
      outcome: "matched",
      detail: "Found /Users/example-user/Vacation/secret.mp4",
    }],
    settingSnapshots: [{
      relativePath: "Private/config.ini",
      keys: ["model"],
      safeValues: { model: "Camera" },
    }],
    videoSpecSummaries: [{
      folder: "Family Trip",
      extensionLowercased: ".mp4",
      fileCount: 2,
      firstTimestamp: "2026-08-13T12:34:56Z",
      lastTimestamp: "2026-08-13T12:36:56Z",
      sampleRelativePaths: ["Family Trip/home-address.mp4"],
      sampleCodecs: ["h264"],
      sampleResolutions: ["3840x2160"],
    }],
    extensionCounts: {
      mp4: 2,
      "person@example.com": 1,
      "Private/clip": 1,
      "123e4567-e89b-12d3-a456-426614174000": 1,
    },
  });

  assert.deepEqual(scan.identifiedCamera.evidence, []);
  assert.deepEqual(scan.candidates[0].evidence, []);
  assert.equal(scan.scanDiagnostics[0].detail, "");
  assert.equal(scan.settingSnapshots[0].relativePath, "");
  assert.equal(scan.videoSpecSummaries[0].folder, ".");
  assert.equal(scan.videoSpecSummaries[0].firstTimestamp, null);
  assert.equal(scan.videoSpecSummaries[0].lastTimestamp, null);
  assert.deepEqual(scan.videoSpecSummaries[0].sampleRelativePaths, []);
  assert.deepEqual(scan.videoSpecSummaries[0].sampleCodecs, ["h264"]);
  assert.deepEqual(scan.extensionCounts, { mp4: 2 });
  assert.equal(JSON.stringify(scan).includes("secret.mp4"), false);
  assert.equal(JSON.stringify(scan).includes("Family Trip"), false);
  assert.equal(JSON.stringify(scan).includes(`/${"Users"}/`), false);
});

test("sanitizeFeedback trims message and preserves kind", () => {
  const record = sanitizeFeedback({ kind: "bug", message: "  it broke  ", contact: " a@b.c " });
  assert.equal(record.kind, "bug");
  assert.equal(record.message, "it broke");
  assert.equal(record.contact, "a@b.c");
});

test("clientFingerprint is stable and salt-dependent", async () => {
  const a1 = await clientFingerprint("203.0.113.5", "salt-one");
  const a2 = await clientFingerprint("203.0.113.5", "salt-one");
  const b = await clientFingerprint("203.0.113.5", "salt-two");
  const unknown = await clientFingerprint("unknown", "salt-one");
  assert.equal(a1, a2);
  assert.notEqual(a1, b);
  assert.match(a1, /^[0-9a-f]{64}$/);
  assert.match(unknown, /^[0-9a-f]{64}$/);
});


test("bounded unfamiliar media basenames survive reviewed private intake; unsafe paths do not", () => {
  const valid = "2026_0930_121758_000266T.MP4";
  const scan = sanitizeScan({filenameSamples: [valid, "2026_1001_005952_000001F.MP4",
    "Family Trip/" + valid, ["person", "example.com.mp4"].join("@"), "wifi_password.MP4",
    "2026_0930_121758_000266T.mp4.exe", "47.61234_-122.12345.mp4",
    ...Array(150).fill(valid)]});
  assert.deepEqual(scan.filenameSamples.slice(0, 2), [valid, "2026_1001_005952_000001F.MP4"]);
  assert.equal(scan.filenameSamples.length, 95);
  assert.deepEqual(scan.filenamePatternSummaries, [
    {redactedPattern: "YYYY_MMDD_HHMMSS_SEQUENCET.MP4", sampledCount: 94},
    {redactedPattern: "YYYY_MMDD_HHMMSS_SEQUENCEF.MP4", sampledCount: 1},
  ]);
  assert.equal(JSON.stringify(scan).includes("Family Trip"), false);
});

test("camera structure and per-file protection survive the final storage sanitizer", () => {
  const filename = "2000_0101_000000_00001F.MP4";
  const sample = {folder:"DCIM/Movie/RO", filename, mode:"protected", outputCategory:"Protected",
    channel:"front", fileSizeBytes:1000, permissionBits:0o444, filesystemReadOnly:false,
    userImmutable:false, systemImmutable:false, volumeReadOnly:false};
  const scan = sanitizeScan({directorySummaries:[{path:"DCIM/Movie/RO", directMediaFileCount:4},
    {path:"Family Trip"}, {path:"../DCIM"}, {path:"/DCIM"}, {path:"DCIM//Movie"}],
    folderSummaries:[{path:"DCIM/Movie/Parking",fileCount:8},{path:"Family Trip"}],
    videoSpecSummaries:[{folder:"DCIM/Movie/Parking"}],
    mediaFileSamples:[sample, {...sample,folder:"Family Trip"}, {...sample,filename:"../secret.mp4"},
      {...sample,folder:"folder-1/Movie",permissionBits:0o644},
      {...sample,permissionBits:null, userImmutable:"yes"}]});
  assert.equal(scan.directorySummaries.length,1);
  assert.equal(scan.directorySummaries[0].path,"DCIM/Movie/RO");
  assert.equal(scan.folderSummaries.length,1);
  assert.equal(scan.videoSpecSummaries[0].folder,"DCIM/Movie/Parking");
  assert.equal(scan.mediaFileSamples.length,3);
  assert.equal(scan.mediaFileSamples[0].filesystemReadOnly,true);
  assert.equal(scan.mediaFileSamples[1].filesystemReadOnly,false);
  assert.equal(scan.mediaFileSamples[2].filesystemReadOnly,null);
  assert.equal(scan.mediaFileSamples[2].userImmutable,null);
  assert.equal(JSON.stringify(scan).includes("Family Trip"),false);
  assert.equal(sanitizeScan({mediaFileSamples:Array(200).fill(sample)}).mediaFileSamples.length,120);
});

test("submission uses a real namespace ID, stores structure and enforces the rate limit", async () => {
  // One limiter and one counter per object name, as in the runtime (was: one shared by every name).
  const limiters = new Map();
  const limiterFor = name => {
    if (!limiters.has(name)) {
      let counter;
      const storage = {get: async () => counter, put: async (_key, value) => { counter = value; }};
      limiters.set(name, new FeedbackRateLimiter({storage:{transaction: async callback => callback(storage)}}));
    }
    return limiters.get(name);
  };
  const ids = new Set();
  const records = [];
  const env = {RATE_LIMIT_SALT:"synthetic-verifier-salt-not-a-secret".repeat(2),
    FEEDBACK_RATE_LIMITER:{idFromName(name) { const id = {name}; ids.add(id); return id; },
      get(id) { assert.ok(ids.has(id), "namespace.get requires an ID from idFromName"); return limiterFor(id.name); }},
    FEEDBACK_KV:{put: async (_key, record) => records.push(JSON.parse(record))}};
  const request = () => new Request("https://example.com/feedback", {method:"POST",
    headers:{"Content-Type":"application/json"},body:JSON.stringify({kind:"bug",message:"Synthetic verifier",
      scan:{directorySummaries:[{path:"DCIM/Movie/RO"}],mediaFileSamples:[{
        folder:"DCIM/Movie/RO",filename:"2000_0101_000000_00001F.MP4",mode:"protected",
        outputCategory:"Protected",channel:"front",permissionBits:0o444}]}})});
  assert.equal((await worker.fetch(request(),env)).status,202);
  assert.equal(records[0].scan.mediaFileSamples[0].filesystemReadOnly,true);
  assert.equal(records[0].scan.directorySummaries[0].path,"DCIM/Movie/RO");
  for (let n = 1; n < 20; n++) assert.equal((await worker.fetch(request(),env)).status,202);
  assert.equal((await worker.fetch(request(),env)).status,429);
  assert.equal(records.length,20);
});

test("storage samples retain paired complete-file measurements without private fields", () => {
  const short = {fileSizeBytes:120000000,durationSeconds:30,width:3840,height:2160,
    nominalFrameRate:30,videoBitrate:16000000,relativePath:"private/location.mp4",
    timestamp:"private",gps:"private",storageBytesPerSecond:999};
  const scan = sanitizeScan({videoSpecSummaries:[{channel:"front",storageRateSamples:[
    short, {...short,durationSeconds:60}, {...short,durationSeconds:0},
    {...short,durationSeconds:Infinity}, {...short,fileSizeBytes:-1},
    {...short,fileSizeBytes:"120000000"}, null,
  ]}]});
  const pairs = scan.videoSpecSummaries[0].storageRateSamples;
  assert.equal(pairs.length,2);
  assert.deepEqual(pairs.map(s=>s.fileSizeBytes/s.durationSeconds),[4000000,2000000]);
  assert.equal(pairs[0].videoBitrate,16000000);
  assert.deepEqual(Object.keys(pairs[0]).sort(),[
    "fileSizeBytes","durationSeconds","width","height","nominalFrameRate","videoBitrate","codec"
  ].sort());
  assert.deepEqual(sanitizeScan({videoSpecSummaries:[{}]}).videoSpecSummaries[0].storageRateSamples,[]);
  assert.equal(sanitizeScan({videoSpecSummaries:[{storageRateSamples:Array(100).fill(short)}]})
    .videoSpecSummaries[0].storageRateSamples.length,64);
});
