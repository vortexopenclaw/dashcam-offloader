import { validDiscovery, projectDiscovery } from "./discovery.js";
import { recognizedDDPAIModel } from "./ddpai-models.js";

const MAX_MESSAGE_LENGTH = 12000;
const MAX_CONTACT_LENGTH = 240;
const MAX_SAMPLE_PATHS = 80;
const MAX_FILENAME_PATTERN_SUMMARIES = 160;
const MAX_FILENAME_SEQUENCE_SUMMARIES = 240;
const MAX_DIRECTORY_SUMMARIES = 160;
const MAX_CLIP_GROUP_SUMMARIES = 160;
const MAX_VIDEO_SPEC_SAMPLES = 64;
const MAX_VIDEO_SPEC_SUMMARIES = 120;
const MAX_SETTING_SNAPSHOTS = 20;
const MAX_SETTING_VALUES = 40;
const MAX_TRAINING_FIELD_LENGTH = 1000;
const MAX_BODY_BYTES = 1024 * 1024;
const RATE_LIMIT_WINDOW_SECONDS = 60 * 60;
const RATE_LIMIT_MAX_POSTS = 20;
// All clients together: accepted (stored) submissions per hour. One fixed limiter instance.
const GLOBAL_RATE_LIMIT_NAME = "global";
const GLOBAL_RATE_LIMIT_MAX_POSTS = 60;
// Count maps: the app sends a handful of keys per map; keep the largest counts.
const MAX_COUNT_MAP_ENTRIES = 64;
// UTF-8 bytes of the stored (pretty-printed) record. A report with every list at the app's
// own limits measures 460-710 KB, so 256 KiB would refuse real reports from large archives.
const MAX_STORED_RECORD_BYTES = 768 * 1024;
const SECURITY_TXT = `Contact: mailto:security@vortexradar.com
Contact: https://www.vortexradar.com/security-contact/
Preferred-Languages: en
Canonical: https://www.vortexradar.com/.well-known/security.txt
Policy: https://www.vortexradar.com/security-contact/
Expires: 2027-06-17T23:59:59Z
`;

function securityTxtResponse(method) {
  return new Response(method === "HEAD" ? null : SECURITY_TXT, {
    headers: {
      "content-type": "text/plain; charset=utf-8",
      "cache-control": "public, max-age=86400",
      "access-control-allow-origin": "*",
    },
  });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (url.pathname === "/.well-known/security.txt" && ["GET", "HEAD"].includes(request.method)) {
      return securityTxtResponse(request.method);
    }

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: responseHeaders(request, env) });
    }

    if (url.pathname !== "/feedback") {
      return json({ error: "not_found" }, 404, request, env);
    }

    if (request.method !== "POST") {
      return json({ error: "method_not_allowed" }, 405, request, env);
    }

    // The Mac app sends no Origin. A browser always does, so refuse browser-originated
    // posts (cross-site spam from visitors' browsers) unless the origin is allowlisted.
    if (!originPermitted(request, env)) {
      return json({ error: "forbidden_origin" }, 403, request, env);
    }

    const rateLimit = await checkRateLimit(request, env);
    if (!rateLimit.ok) {
      return json(
        { error: "rate_limited" },
        429,
        request,
        env,
        { "Retry-After": String(rateLimit.retryAfterSeconds) }
      );
    }

    const contentLength = Number(request.headers.get("Content-Length") || "0");
    if (contentLength > MAX_BODY_BYTES) {
      return json({ error: "payload_too_large" }, 413, request, env);
    }

    let body;
    try {
      body = await readJSONBody(request);
    } catch (error) {
      if (error instanceof RangeError) {
        return json({ error: "payload_too_large" }, 413, request, env);
      }
      return json({ error: "invalid_json" }, 400, request, env);
    }

    const validation = validateFeedback(body);
    if (!validation.ok) {
      return json({ error: validation.error }, 400, request, env);
    }

    const receivedAt = new Date().toISOString();
    const id = crypto.randomUUID();
    const record = {
      id,
      receivedAt,
      source: "dashcam-offloader-app",
      ...sanitizeFeedback(body),
    };

    if (!hasStorageBinding(env)) {
      return json({ error: "storage_not_configured" }, 503, request, env);
    }

    const serialized = JSON.stringify(record, null, 2);
    if (new TextEncoder().encode(serialized).byteLength > MAX_STORED_RECORD_BYTES) {
      return json({ error: "payload_too_large" }, 413, request, env);
    }

    // Counted last, so only submissions that are about to be stored use the shared budget.
    const globalRateLimit = await checkGlobalRateLimit(env);
    if (!globalRateLimit.ok) {
      return json(
        { error: "rate_limited" },
        429,
        request,
        env,
        { "Retry-After": String(globalRateLimit.retryAfterSeconds) }
      );
    }

    await storeRecord(env, id, record, serialized);

    return json({ ok: true, id }, 202, request, env);
  },
};

async function checkRateLimit(request, env) {
  const salt = String(env.RATE_LIMIT_SALT || "");
  if (!env.FEEDBACK_RATE_LIMITER || salt.length < 32) {
    return { ok: false, retryAfterSeconds: RATE_LIMIT_WINDOW_SECONDS };
  }

  const clientID = await hashedClientID(request, env);
  const objectID = env.FEEDBACK_RATE_LIMITER.idFromName(clientID);
  const response = await env.FEEDBACK_RATE_LIMITER.get(objectID).fetch("https://rate-limit/check", {
    method: "POST",
  });
  return response.json();
}

// Client names are 64 hex characters, so the fixed name cannot collide with a client.
async function checkGlobalRateLimit(env) {
  const objectID = env.FEEDBACK_RATE_LIMITER.idFromName(GLOBAL_RATE_LIMIT_NAME);
  const response = await env.FEEDBACK_RATE_LIMITER.get(objectID).fetch(
    `https://rate-limit/check?max=${GLOBAL_RATE_LIMIT_MAX_POSTS}`,
    { method: "POST" }
  );
  return response.json();
}

// The limiter is reachable only through the Worker's own binding. No `max` means the per-client cap.
function rateLimitMaxPosts(request) {
  try {
    const max = Number(new URL(typeof request === "string" ? request : request.url).searchParams.get("max"));
    return Number.isSafeInteger(max) && max >= 1 && max <= 100000 ? max : RATE_LIMIT_MAX_POSTS;
  } catch {
    return RATE_LIMIT_MAX_POSTS;
  }
}

export class FeedbackRateLimiter {
  constructor(state) {
    this.state = state;
  }

  async fetch(request) {
    const maxPosts = rateLimitMaxPosts(request);
    const now = Date.now();
    const windowStart = Math.floor(now / (RATE_LIMIT_WINDOW_SECONDS * 1000));
    const result = await this.state.storage.transaction(async (storage) => {
      const stored = await storage.get("current");
      const current = stored?.windowStart === windowStart ? stored : { windowStart, count: 0 };
      if (current.count >= maxPosts) {
        const nextWindowAt = (windowStart + 1) * RATE_LIMIT_WINDOW_SECONDS * 1000;
        return { ok: false, retryAfterSeconds: Math.max(1, Math.ceil((nextWindowAt - now) / 1000)) };
      }
      current.count += 1;
      await storage.put("current", current);
      return { ok: true };
    });
    return Response.json(result);
  }
}

async function readJSONBody(request) {
  const reader = request.body?.getReader();
  if (!reader) throw new Error("missing_body");
  const chunks = [];
  let byteLength = 0;
  while (true) {
    const { value, done } = await reader.read();
    if (done) break;
    byteLength += value.byteLength;
    if (byteLength > MAX_BODY_BYTES) throw new RangeError("payload_too_large");
    chunks.push(value);
  }
  const bytes = new Uint8Array(byteLength);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return JSON.parse(new TextDecoder().decode(bytes));
}

async function hashedClientID(request, env) {
  const rawClient = request.headers.get("CF-Connecting-IP") || "unknown";
  return clientFingerprint(rateLimitClientKey(rawClient), String(env.RATE_LIMIT_SALT || ""));
}

// One subscriber usually controls a whole IPv6 /64, so per-address counters let a
// single client rotate through addresses without limit. Count IPv6 by /64 prefix.
function rateLimitClientKey(rawClient) {
  const address = String(rawClient).trim().toLowerCase();
  if (!address.includes(":") || !/^[0-9a-f:.]+$/.test(address)) return address;
  const mapped = /^::ffff:(\d{1,3}(?:\.\d{1,3}){3})$/.exec(address);
  if (mapped) return mapped[1];
  const halves = address.split("::");
  if (halves.length > 2) return address;
  const head = halves[0] ? halves[0].split(":") : [];
  const tail = halves.length === 2 && halves[1] ? halves[1].split(":") : [];
  if (halves.length === 1 && head.length !== 8) return address;
  const missing = 8 - head.length - tail.length;
  if (missing < 0 || [...head, ...tail].some((group) => !/^[0-9a-f]{1,4}$/.test(group))) return address;
  const groups = [...head, ...Array(missing).fill("0"), ...tail];
  return `${groups.slice(0, 4).map((group) => group.replace(/^0+(?=.)/, "")).join(":")}::/64`;
}

async function clientFingerprint(rawClient, salt) {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(`${salt}:${rawClient}`)
  );
  return [...new Uint8Array(digest)]
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

function validateFeedback(body) {
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return { ok: false, error: "body_must_be_object" };
  }

  if (!["bug", "feature", "training", "other"].includes(body.kind)) {
    return { ok: false, error: "invalid_kind" };
  }

  if (typeof body.message !== "string" || body.message.trim().length === 0) {
    return { ok: false, error: "message_required" };
  }

  if (body.message.length > MAX_MESSAGE_LENGTH) {
    return { ok: false, error: "message_too_long" };
  }

  if (body.contact && (typeof body.contact !== "string" || body.contact.length > MAX_CONTACT_LENGTH)) {
    return { ok: false, error: "invalid_contact" };
  }

  if (body.kind === "training") {
    if (!body.training || typeof body.training !== "object" || Array.isArray(body.training)) {
      return { ok: false, error: "training_required" };
    }
    for (const field of ["manufacturer", "model", "channelSetup"]) {
      if (typeof body.training[field] !== "string" || body.training[field].trim().length === 0) {
        return { ok: false, error: `training_${field}_required` };
      }
      if (body.training[field].length > MAX_TRAINING_FIELD_LENGTH) {
        return { ok: false, error: `training_${field}_too_long` };
      }
    }
  }

  if (body.scan !== null && body.scan !== undefined) {
    const scan = body.scan;
    if (typeof scan !== "object" || Array.isArray(scan)) {
      return { ok: false, error: "invalid_scan" };
    }
    if (!validDiscovery(scan.discovery)) return {ok:false,error:"invalid_discovery"};
    if (!validComponentMetadata(scan)) {
      return {ok: false, error: "invalid_component_metadata"};
    }
    if (Array.isArray(scan.sampleRelativePaths) && scan.sampleRelativePaths.length > MAX_SAMPLE_PATHS) {
      return { ok: false, error: "too_many_sample_paths" };
    }
    if (Array.isArray(scan.settingSnapshots) && scan.settingSnapshots.length > MAX_SETTING_SNAPSHOTS) {
      return { ok: false, error: "too_many_setting_snapshots" };
    }
    const sanitized = sanitizeScan(scan);
    const bySource = new Map(), byPath = new Map();
    for (const sample of [...sanitized.mediaFileSamples, ...sanitized.videoSpecSummaries.flatMap(summary => summary.storageRateSamples)]) {
      if (!sample.sourceIdentifier) continue;
      const path = JSON.stringify([sample.folder, sample.filename]);
      if ((bySource.has(sample.sourceIdentifier) && bySource.get(sample.sourceIdentifier) !== path) ||
          (byPath.has(path) && byPath.get(path) !== sample.sourceIdentifier)) {
        return {ok:false, error:"conflicting_media_identity"};
      }
      bySource.set(sample.sourceIdentifier, path);
      byPath.set(path, sample.sourceIdentifier);
    }
  }

  return { ok: true };
}

function sanitizeFeedback(body) {
  const scan = body.scan && typeof body.scan === "object" && !Array.isArray(body.scan) ? sanitizeScan(body.scan) : null;

  return {
    kind: body.kind,
    message: body.message.trim(),
    contact: String(body.contact || "").trim(),
    appVersion: appVersionValue(body.appVersion),
    createdAt: timestampValue(body.createdAt),
    training: body.training && typeof body.training === "object" && !Array.isArray(body.training)
      ? sanitizeTraining(body.training) : null,
    scan,
  };
}

// Client-supplied but not user-typed: keep only the shapes the app produces.
function appVersionValue(value) {
  return typeof value === "string" && /^[A-Za-z0-9][A-Za-z0-9 ._+()-]{0,63}$/.test(value) ? value : "";
}

function timestampValue(value) {
  return typeof value === "string" &&
    /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})$/.test(value) ? value : "";
}

// A file extension is the tail of a user-controlled name: keep short ASCII tokens only.
function extensionKey(value) {
  const key = stringValue(value).trim().toLowerCase();
  return /^[a-z0-9]{1,10}$/.test(key) ? key : "";
}

function extensionCountMap(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return {};
  const result = {};
  for (const [key, count] of Object.entries(value)) {
    const safeKey = extensionKey(key);
    if (safeKey) result[safeKey] = (result[safeKey] || 0) + numberValue(count);
  }
  return boundedCountMap(result);
}

// Like the array fields, an oversized map is cut down rather than refused. Maps within
// the limit are returned untouched. Otherwise the largest counts win (earlier key on a tie)
// and the kept keys stay in their original order.
function boundedCountMap(map) {
  const entries = Object.entries(map);
  if (entries.length <= MAX_COUNT_MAP_ENTRIES) return map;
  const kept = new Set(entries
    .map(([key, count], index) => ({ key, count, index }))
    .sort((a, b) => (b.count - a.count) || (a.index - b.index))
    .slice(0, MAX_COUNT_MAP_ENTRIES)
    .map((entry) => entry.key));
  const result = {};
  for (const [key, count] of entries) {
    if (kept.has(key)) result[key] = count;
  }
  return result;
}

// Camera make/model labels: catalog-style names, never paths, addresses or coordinates.
function cameraLabel(value) {
  const label = stringValue(value).trim();
  const word = "[\\p{L}\\p{N}][\\p{L}\\p{N} ._+()\\[\\]&'-]*";
  return label.length <= 80 && new RegExp(`^${word}(?: / ${word})*$`, "u").test(label) &&
    !isSensitiveSettingPair(label, "") ? label : "";
}

function sanitizeTraining(training) {
  return {
    manufacturer: stringValue(training.manufacturer).trim(),
    model: stringValue(training.model).trim(),
    channelSetup: stringValue(training.channelSetup).trim(),
    notes: stringValue(training.notes).trim(),
  };
}

function safeMediaBasename(name) {
  // Match the producer's UTF-8 byte budget and Unicode safety; keep accepted names verbatim.
  return typeof name === "string" &&
    new TextEncoder().encode(name).length <= 180 && !name.startsWith(".") &&
    !name.includes("..") && !/[/\\\p{Cc}\p{Cf}\p{Cs}\p{Zl}\p{Zp}]/u.test(name) &&
    !/(?:wifi|password|credential|gps|serial)|[^\s@]+@[^\s@]+\.[^\s@]+|\d{1,3}\.\d{3,}|(?<![\d.])\d{1,3}\.\d+\s*°?\s*[NSEW](?![a-z])|(?<![a-z])[NSEW]\s*\d{1,3}\.\d+/i.test(name) &&
    /.+\.(?:mp4|mov|m4v|avi|ts|mts|m2ts|jpg|jpeg|png)$/i.test(name);
}

function sampledFilenamePatterns(names) {
  const counts = new Map();
  for (const name of names) {
    const match = /^\d{4}_\d{4}_\d{6}_\d{1,9}(PF|PR|PI|PT|F|R|I|T)\.(MP4|MOV|JPG|JPEG)$/i.exec(name);
    if (!match) continue;
    const pattern = `YYYY_MMDD_HHMMSS_SEQUENCE${match[1].toUpperCase()}.${match[2].toUpperCase()}`;
    counts.set(pattern, (counts.get(pattern) || 0) + 1);
  }
  return [...counts].map(([redactedPattern, sampledCount]) => ({redactedPattern, sampledCount}));
}

const CAMERA_DIRECTORIES = new Set([
  "dcim", "movie", "movies", "photo", "photos", "parking", "park", "ro", "normal",
  "event", "events", "emergency", "manual", "protected", "record", "recordings",
  "video", "videos", "front", "rear", "interior", "cabin", "telephoto", "side",
  "continuous", "motion", "impact", "timelapse", "sos", "cont_rec", "evt_rec",
  "manual_rec", "parking_rec", "motion_rec", "sos_rec", "incabin_rec", "normal_rec",
  "event_rec", "park_rec", "inf_rec", "photo_rec", "blackvue", "teslacam", "recentclips",
  "savedclips", "sentryclips", "roadscout", "escort_m1", "maxcam360c", "rec", "clip",
  "inf", "pevent", "lapse", "lockedvideo", "secvideo", "safety_box", "bookmark",
  "originalfiles", "panophoto", "private", "avchd", "m4root", "360cardvr", "100",
  "back_emr", "back_norm", "front_emer", "rear_emer", "front_norm", "rear_norm",
  "emr", "norm", "motion_timelapse_rec", "inside",
]);

function cameraFolder(path) {
  if (path === ".") return path;
  if (typeof path !== "string" || path.length > 1024 || /[\x00-\x1f\x7f\\]/.test(path)) return null;
  const parts = path.split("/");
  return parts.length <= 12 && parts.every(part => CAMERA_DIRECTORIES.has(part.toLowerCase()) ||
    /^(?:\d{3}[A-Za-z]{3,8}|folder-[1-9]\d{0,3})$/.test(part)) ? path : null;
}

function privateIdentity(sample) {
  const sourceIdentifier = typeof sample.sourceIdentifier === "string" && /^source-[1-9]\d{0,8}$/.test(sample.sourceIdentifier) && !/[\x00-\x1f\x7f]/.test(sample.sourceIdentifier)
    ? sample.sourceIdentifier : null;
  const folder = cameraFolder(sample.folder);
  return sourceIdentifier && folder && safeMediaBasename(sample.filename)
    ? {sourceIdentifier, filename: sample.filename, folder} : {};
}

function mediaFileSample(sample) {
  if (!sample || typeof sample !== "object" || Array.isArray(sample)) return null;
  const folder = cameraFolder(sample.folder);
  if (!folder || !safeMediaBasename(sample.filename)) return null;
  const bits = Number.isInteger(sample.permissionBits) && sample.permissionBits >= 0 && sample.permissionBits <= 0o777
    ? sample.permissionBits : null;
  const flag = value => typeof value === "boolean" ? value : null;
  const token = value => typeof value === "string" && /^[a-zA-Z0-9 _/-]{1,80}$/.test(value) ? value : null;
  return {...privateIdentity(sample), folder, filename: sample.filename, mode: token(sample.mode),
    outputCategory: token(sample.outputCategory), channel: token(sample.channel),
    fileSizeBytes: nullableNumber(sample.fileSizeBytes), permissionBits: bits,
    filesystemReadOnly: bits === null ? null : (bits & 0o222) === 0,
    userImmutable: flag(sample.userImmutable), systemImmutable: flag(sample.systemImmutable),
    volumeReadOnly: flag(sample.volumeReadOnly)};
}

const componentCount = value => Number.isSafeInteger(value) && value >= 0;
const componentModel = value => value === null || (typeof value === "string" &&
  value.trim() === value && [...value].length > 0 && [...value].length <= 80 && new TextEncoder().encode(value).length <= 240 &&
  /^[\p{L}\p{Nd} _().+\-]+$/u.test(value));
const componentFirmware = value => value === null || (typeof value === "string" && value.length <= 64 &&
  !/[^\x20-\x7e]/.test(value) &&
  /^[vV]?[0-9]{1,4}(?:\.[0-9]{1,6}){1,5}(?:[_+\-][A-Za-z0-9.-]{1,32})?$/.test(value));

function componentEntry(entry) {
  if (!entry || typeof entry !== "object" || Array.isArray(entry) ||
      entry.manufacturer !== "DDPAI" || !["logging_device", "rear", "inside"].includes(entry.component) ||
      !["ddpai_ui_device_info", "ddpai_product_info"].includes(entry.sourceKind) ||
      typeof entry.sourceFile !== "string" ||
      /[\x00-\x1f\x7f]/.test(entry.sourceFile) ||
      !(entry.sourceKind === "ddpai_ui_device_info"
        ? /^DCIM\/207log\/ui\/ui_[0-9]{14}_[0-9]{3}\.log$/.test(entry.sourceFile)
        : entry.component === "logging_device" && /^DCIM\/207log\/[0-9]{14}_[0-9]{3}\.log$/.test(entry.sourceFile)) ||
      !Number.isSafeInteger(entry.sourceLine) || entry.sourceLine < 1 ||
      !componentModel(entry.reportedModel) || !componentModel(entry.model) || !componentFirmware(entry.firmwareVersion) ||
      (entry.reportedModel === null && entry.firmwareVersion === null) ||
      entry.model !== recognizedDDPAIModel(entry.reportedModel) ||
      entry.identityEstablished !== (entry.model !== null)) return null;
  return {manufacturer: "DDPAI", component: entry.component, reportedModel: entry.reportedModel,
    model: entry.model, firmwareVersion: entry.firmwareVersion, sourceKind: entry.sourceKind,
    sourceFile: entry.sourceFile, sourceLine: entry.sourceLine, identityEstablished: entry.identityEstablished};
}

function validComponentMetadata(scan) {
  const entries = scan.componentMetadata, coverage = scan.componentMetadataCoverage;
  if (entries === undefined && coverage === undefined) return true;
  // Swift optional fields are omitted, not null. Existing reports need neither field.
  if (!Array.isArray(entries) || entries.length > 32 || entries.some(entry => !componentEntry(entry)) ||
      !coverage || typeof coverage !== "object" || Array.isArray(coverage)) return false;
  return [coverage.inspectedFiles, coverage.retainedEntries, coverage.omittedEntries].every(componentCount) &&
    typeof coverage.limited === "boolean" && coverage.retainedEntries === entries.length &&
    (coverage.omittedEntries === 0 || coverage.limited) &&
    (entries.length === 0 || coverage.inspectedFiles > 0);
}

function sanitizeScan(scan) {
  const filenameSamples = Array.isArray(scan.filenameSamples)
    ? scan.filenameSamples.slice(0, 100).filter(safeMediaBasename)
    : [];
  const result = {
    // Names and paths can be personal data on NAS and regular-video imports.
    identifiedCamera: sanitizeIdentifiedCamera(scan.identifiedCamera),
    selectedProfileID: optionalString(scan.selectedProfileID),
    selectedProfileName: optionalString(scan.selectedProfileName),
    scannedFiles: numberValue(scan.scannedFiles),
    copyableItems: numberValue(scan.copyableItems),
    excludedItems: numberValue(scan.excludedItems),
    categoryCounts: countMap(scan.categoryCounts),
    modeCounts: countMap(scan.modeCounts),
    displayModeCounts: countMap(scan.displayModeCounts),
    outputCategoryCounts: countMap(scan.outputCategoryCounts),
    channelCounts: countMap(scan.channelCounts),
    extensionCounts: extensionCountMap(scan.extensionCounts),
    mediaExtensionCounts: extensionCountMap(scan.mediaExtensionCounts),
    unrecognizedExtensionCounts: extensionCountMap(scan.unrecognizedExtensionCounts),
    timestampSourceCounts: countMap(scan.timestampSourceCounts),
    suspiciousTimestampItems: numberValue(scan.suspiciousTimestampItems),
    inferredParkingPatternCounts: countMap(scan.inferredParkingPatternCounts),
    // Exact bounded reviewed media basenames, including unfamiliar camera grammars; never host paths.
    filenameSamples,
    filenamePatternSummaries: sampledFilenamePatterns(filenameSamples),
    directorySummaries: Array.isArray(scan.directorySummaries) ? scan.directorySummaries.slice(0, 160)
      .filter(summary => summary && cameraFolder(summary.path)).map(summary => ({
        ...sanitizeDirectorySummary(summary), path: cameraFolder(summary.path), sampleFilenames: []
      })) : [],
    folderSummaries: Array.isArray(scan.folderSummaries) ? scan.folderSummaries.slice(0, 160)
      .filter(summary => summary && cameraFolder(summary.path)).map(sanitizeFolderSummary).filter(Boolean) : [],
    rootFolders: Array.isArray(scan.rootFolders) ? scan.rootFolders.slice(0, 160).filter(path => cameraFolder(path)) : [],
    mediaFileSamples: Array.isArray(scan.mediaFileSamples) ? scan.mediaFileSamples.slice(0, 120).map(mediaFileSample).filter(Boolean) : [],
    videoSpecSamples: [],
    videoSpecSummaries: Array.isArray(scan.videoSpecSummaries)
      ? scan.videoSpecSummaries.slice(0, MAX_VIDEO_SPEC_SUMMARIES).map(sanitizeVideoSpecSummary).filter(Boolean)
      : [],
    settingSnapshots: Array.isArray(scan.settingSnapshots)
      ? scan.settingSnapshots.slice(0, MAX_SETTING_SNAPSHOTS).map(sanitizeSettingSnapshot).filter(Boolean)
      : [],
    candidates: Array.isArray(scan.candidates)
      ? scan.candidates.slice(0, 12).map(sanitizeCandidate).filter(Boolean)
      : [],
    scanDiagnostics: Array.isArray(scan.scanDiagnostics)
      ? scan.scanDiagnostics.slice(0, 40).map(sanitizeScanDiagnostic).filter(Boolean)
      : [],
  };
  if (scan.discovery !== undefined && validDiscovery(scan.discovery)) result.discovery = projectDiscovery(scan.discovery);
  if (validComponentMetadata(scan) && Array.isArray(scan.componentMetadata)) {
    result.componentMetadata = scan.componentMetadata.map(componentEntry);
    const coverage = scan.componentMetadataCoverage;
    result.componentMetadataCoverage = {inspectedFiles: coverage.inspectedFiles,
      retainedEntries: result.componentMetadata.length, omittedEntries: coverage.omittedEntries, limited: coverage.limited};
  }
  if (typeof scan.selectedProfileWasManuallyChosen === "boolean") {
    result.selectedProfileWasManuallyChosen = scan.selectedProfileWasManuallyChosen;
  }
  if (scan.evidenceCounts && typeof scan.evidenceCounts === "object") {
    const count = value => Number.isSafeInteger(value) && value >= 0 ? value : 0;
    const pairs = result.videoSpecSummaries.flatMap(summary => summary.storageRateSamples);
    const retainedIdentities = new Set([...result.mediaFileSamples, ...pairs]
      .map(sample => sample.sourceIdentifier).filter(Boolean)).size;
    const inventoriedMedia = count(scan.evidenceCounts.inventoriedMedia);
    const inventoriedVideos = count(scan.evidenceCounts.inventoriedVideos);
    result.evidenceCounts = {inventoriedMedia, inventoriedVideos,
      measuredVideos: count(scan.evidenceCounts.measuredVideos), retainedIdentities,
      omittedIdentities: Math.max(0, inventoriedMedia - retainedIdentities),
      retainedMeasurements: pairs.length, omittedMeasurements: Math.max(0, inventoriedVideos - pairs.length)};
  }
  return result;
}

function sanitizeDirectorySummary(summary) {
  if (!summary || typeof summary !== "object" || Array.isArray(summary)) {
    return null;
  }

  const path = sanitizePath(summary.path || ".");
  if (!path) {
    return null;
  }

  return {
    path,
    depth: numberValue(summary.depth),
    childDirectoryCount: numberValue(summary.childDirectoryCount),
    directFileCount: numberValue(summary.directFileCount),
    directMediaFileCount: numberValue(summary.directMediaFileCount),
    directSupportFileCount: numberValue(summary.directSupportFileCount),
    directHiddenFileCount: numberValue(summary.directHiddenFileCount),
    directPlaceholderFileCount: numberValue(summary.directPlaceholderFileCount),
    directTotalFileSizeBytes: numberValue(summary.directTotalFileSizeBytes),
    extensionCounts: extensionCountMap(summary.extensionCounts),
    sampleFilenames: safePathList(summary.sampleFilenames, 8),
  };
}

function sanitizeIdentifiedCamera(camera) {
  if (!camera || typeof camera !== "object" || Array.isArray(camera)) {
    return null;
  }

  const manufacturer = cameraLabel(camera.manufacturer);
  const model = cameraLabel(camera.model);
  if (!manufacturer || !model) {
    return null;
  }

  return {
    manufacturer,
    model,
    evidence: [],
    isSupported: Boolean(camera.isSupported),
  };
}

function sanitizeFolderSummary(summary) {
  if (!summary || typeof summary !== "object" || Array.isArray(summary)) {
    return null;
  }

  const path = sanitizePath(summary.path);
  if (!path) {
    return null;
  }

  return {
    path,
    fileCount: numberValue(summary.fileCount),
    mediaFileCount: numberValue(summary.mediaFileCount),
    supportFileCount: numberValue(summary.supportFileCount),
    totalFileSizeBytes: numberValue(summary.totalFileSizeBytes),
    minFileSizeBytes: nullableNumber(summary.minFileSizeBytes),
    maxFileSizeBytes: nullableNumber(summary.maxFileSizeBytes),
    extensionCounts: extensionCountMap(summary.extensionCounts),
  };
}

function sanitizeFilenamePatternSummary(summary) {
  if (!summary || typeof summary !== "object" || Array.isArray(summary)) {
    return null;
  }

  const folder = sanitizePath(summary.folder || ".");
  const redactedPattern = stringValue(summary.redactedPattern);
  if (!folder || !redactedPattern || isSensitiveSettingPair(redactedPattern, "")) {
    return null;
  }

  return {
    folder,
    extensionLowercased: extensionKey(summary.extensionLowercased),
    redactedPattern,
    fileCount: numberValue(summary.fileCount),
    totalFileSizeBytes: numberValue(summary.totalFileSizeBytes),
    sampleRelativePaths: safePathList(summary.sampleRelativePaths, 8),
  };
}

function sanitizeFilenameSequenceSummary(summary) {
  if (!summary || typeof summary !== "object" || Array.isArray(summary)) {
    return null;
  }

  const folder = sanitizePath(summary.folder || ".");
  const prefix = stringValue(summary.prefix).trim();
  if (!folder || !prefix || isSensitiveSettingPair(prefix, "")) {
    return null;
  }

  return {
    folder,
    prefix,
    extensionLowercased: extensionKey(summary.extensionLowercased),
    fileCount: numberValue(summary.fileCount),
    firstSequence: nullableNumber(summary.firstSequence),
    lastSequence: nullableNumber(summary.lastSequence),
    totalFileSizeBytes: numberValue(summary.totalFileSizeBytes),
    sampleRelativePaths: safePathList(summary.sampleRelativePaths, 8),
  };
}

function sanitizeClipGroupSummary(summary) {
  if (!summary || typeof summary !== "object" || Array.isArray(summary)) {
    return null;
  }

  return {
    folder: ".",
    extensionLowercased: extensionKey(summary.extensionLowercased),
    mode: optionalString(summary.mode),
    displayMode: optionalString(summary.displayMode),
    outputCategory: optionalString(summary.outputCategory),
    channel: optionalString(summary.channel),
    displayChannel: optionalString(summary.displayChannel),
    inferredParkingPattern: optionalString(summary.inferredParkingPattern),
    fileCount: numberValue(summary.fileCount),
    totalFileSizeBytes: numberValue(summary.totalFileSizeBytes),
    minFileSizeBytes: nullableNumber(summary.minFileSizeBytes),
    maxFileSizeBytes: nullableNumber(summary.maxFileSizeBytes),
    firstTimestamp: null,
    lastTimestamp: null,
    timestampSourceCounts: countMap(summary.timestampSourceCounts),
    sampleRelativePaths: [],
  };
}

function sanitizeVideoSpecSample(sample) {
  if (!sample || typeof sample !== "object" || Array.isArray(sample)) {
    return null;
  }

  return {
    relativePath: "",
    extensionLowercased: extensionKey(sample.extensionLowercased),
    fileSizeBytes: nullableNumber(sample.fileSizeBytes),
    mode: optionalString(sample.mode),
    displayMode: optionalString(sample.displayMode),
    outputCategory: optionalString(sample.outputCategory),
    channel: optionalString(sample.channel),
    inferredParkingPattern: optionalString(sample.inferredParkingPattern),
    codec: optionalString(sample.codec),
    width: nullableNumber(sample.width),
    height: nullableNumber(sample.height),
    nominalFrameRate: nullableNumber(sample.nominalFrameRate),
    estimatedBitrate: nullableNumber(sample.estimatedBitrate),
    durationSeconds: nullableNumber(sample.durationSeconds),
  };
}

// Private linked identities are optional; legacy numerical evidence remains intact.
function sanitizeStorageRateSample(sample) {
  if (!sample || typeof sample !== "object" || Array.isArray(sample)) return null;
  const size = sample.fileSizeBytes, duration = sample.durationSeconds;
  if (!Number.isSafeInteger(size) || size <= 0 || size > 1e12 ||
      !Number.isFinite(duration) || duration <= 0 || duration > 86400) return null;
  const positive = (value, max) => Number.isFinite(value) && value > 0 && value <= max ? value : null;
  return {
    ...privateIdentity(sample),
    fileSizeBytes: size,
    durationSeconds: duration,
    width: positive(sample.width, 32768),
    height: positive(sample.height, 32768),
    nominalFrameRate: positive(sample.nominalFrameRate, 1000),
    videoBitrate: positive(sample.videoBitrate, 1e10),
    codec: sanitizeCodec(sample.codec),
  };
}

function sanitizeCodec(value) {
  // Codec labels are not paths. The native HEVC label intentionally contains '/'.
  // Keep this separate from aggregateKey's privacy-sensitive path rejection.
  return ["H.264", "H.265 / HEVC"].includes(value) ||
    (typeof value === "string" && /^[A-Za-z0-9]{4}$/.test(value)) ? value : null;
}

function sanitizeVideoSpecSummary(summary) {
  if (!summary || typeof summary !== "object" || Array.isArray(summary)) {
    return null;
  }

  return {
    folder: cameraFolder(summary.folder) || ".",
    extensionLowercased: extensionKey(summary.extensionLowercased),
    mode: optionalString(summary.mode),
    displayMode: optionalString(summary.displayMode),
    outputCategory: optionalString(summary.outputCategory),
    channel: optionalString(summary.channel),
    inferredParkingPattern: optionalString(summary.inferredParkingPattern),
    fileCount: numberValue(summary.fileCount),
    totalFileSizeBytes: numberValue(summary.totalFileSizeBytes),
    minFileSizeBytes: nullableNumber(summary.minFileSizeBytes),
    maxFileSizeBytes: nullableNumber(summary.maxFileSizeBytes),
    firstTimestamp: null,
    lastTimestamp: null,
    timestampSourceCounts: countMap(summary.timestampSourceCounts),
    sampleRelativePaths: [],
    sampleCodecs: Array.isArray(summary.sampleCodecs) ? summary.sampleCodecs.slice(0, 6).map(sanitizeCodec).filter(Boolean) : [],
    sampleResolutions: stringList(summary.sampleResolutions, 6),
    sampleFrameRates: numberList(summary.sampleFrameRates, 6),
    sampleBitrateMin: nullableNumber(summary.sampleBitrateMin),
    sampleBitrateMax: nullableNumber(summary.sampleBitrateMax),
    sampleDurationMin: nullableNumber(summary.sampleDurationMin),
    sampleDurationMax: nullableNumber(summary.sampleDurationMax),
    storageRateSamples: Array.isArray(summary.storageRateSamples)
      ? summary.storageRateSamples.slice(0, 64).map(sanitizeStorageRateSample).filter(Boolean)
      : [],
  };
}

function sanitizeSettingSnapshot(snapshot) {
  if (!snapshot || typeof snapshot !== "object" || Array.isArray(snapshot)) {
    return null;
  }

  const rawValues = snapshot.safeValues && typeof snapshot.safeValues === "object" && !Array.isArray(snapshot.safeValues)
    ? snapshot.safeValues
    : {};
  const safeValues = {};

  for (const [key, value] of Object.entries(rawValues).slice(0, MAX_SETTING_VALUES)) {
    if (isSafeSettingPair(key, value)) {
      safeValues[stringValue(key)] = stringValue(value);
    }
  }

  const keys = Array.isArray(snapshot.keys)
    ? snapshot.keys
        .slice(0, MAX_SETTING_VALUES)
        .map(stringValue)
        .filter((key) => isSafeSettingPair(key, ""))
    : Object.keys(safeValues);

  if (keys.length === 0 && Object.keys(safeValues).length === 0) {
    return null;
  }

  return {
    relativePath: "",
    keys,
    safeValues,
  };
}

function sanitizeCandidate(candidate) {
  if (!candidate || typeof candidate !== "object" || Array.isArray(candidate)) return null;
  return {
    profileID: aggregateKey(candidate.profileID),
    profileName: aggregateKey(candidate.profileName),
    score: numberValue(candidate.score),
    confidence: aggregateKey(candidate.confidence),
    evidence: [],
  };
}

function sanitizeScanDiagnostic(diagnostic) {
  if (!diagnostic || typeof diagnostic !== "object" || Array.isArray(diagnostic)) return null;
  return {
    stage: aggregateKey(diagnostic.stage),
    profileID: optionalString(diagnostic.profileID),
    profileName: optionalString(diagnostic.profileName),
    outcome: aggregateKey(diagnostic.outcome),
    detail: "",
  };
}

function countMap(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    return {};
  }

  const result = {};
  for (const [key, count] of Object.entries(value)) {
    const safeKey = aggregateKey(key);
    if (safeKey) result[safeKey] = numberValue(count);
  }
  return boundedCountMap(result);
}

function aggregateKey(value) {
  const key = stringValue(value).trim().slice(0, 64);
  if (!key || isSensitiveSettingPair(key, "")) return "";
  if (/[@/\\]/.test(key) || /^[0-9a-f]{8}-[0-9a-f-]{27}$/i.test(key)) return "";
  return /^[\p{L}\p{N}][\p{L}\p{N} ._+()\[\]-]*$/u.test(key) ? key : "";
}

function stringValue(value) {
  return typeof value === "string" ? value.slice(0, 1000) : "";
}

function sanitizePath(value) {
  return stringValue(value)
    .split("/")
    .filter((part) => !isSensitiveSettingPair(part, ""))
    .join("/")
    .slice(0, 1000);
}

function safePathList(value, limit) {
  if (!Array.isArray(value)) {
    return [];
  }
  const result = [];
  for (const item of value.slice(0, limit)) {
    const raw = stringValue(item);
    if (!raw || isSensitiveSettingPair(raw, "")) {
      continue;
    }
    const sanitized = sanitizePath(raw);
    if (sanitized) {
      result.push(sanitized);
    }
  }
  return result;
}

function stringList(value, limit) {
  if (!Array.isArray(value)) {
    return [];
  }
  return value
    .slice(0, limit)
    .map(aggregateKey)
    .filter((item) => item.length > 0);
}

function numberList(value, limit) {
  if (!Array.isArray(value)) {
    return [];
  }
  return value
    .slice(0, limit)
    .map(nullableNumber)
    .filter((item) => item !== null);
}

function optionalString(value) {
  const result = aggregateKey(value);
  return result || null;
}

function numberValue(value) {
  return Number.isFinite(value) ? value : 0;
}

function nullableNumber(value) {
  return Number.isFinite(value) ? value : null;
}

function isSafeSettingPair(key, value) {
  return !isSensitiveSettingPair(key, value) && isUsefulSettingKey(key);
}

// Exact keys only, mirroring the native discovery vocabulary (discovery.js groups).
// Substring matching let identifiers through: "ev" matched "device_id".
const USEFUL_SETTING_KEYS = new Set([
  "manufacturer", "make", "vendor", "brand",
  "model", "model_name", "camera_model", "device_model", "product_model", "dev_model",
  "rear_model", "inside_model", "front_model", "rc_model",
  "firmware", "firmware_version", "fw_version", "fw", "soft_version", "software_version",
  "rear_version", "inside_version", "micom_version",
  "build", "build_version", "version", "hardware_version",
  "resolution", "width", "height", "fps", "frame_rate", "bitrate", "quality", "hdr",
  "parking_mode", "time_lapse", "codec",
]);

function isUsefulSettingKey(key) {
  return USEFUL_SETTING_KEYS.has(stringValue(key).toLowerCase().replace(/[- ]/g, "_"));
}

function isSensitiveSettingPair(key, value) {
  const combined = `${stringValue(key)} ${stringValue(value)}`.toLowerCase();
  const sensitiveFragments = [
    "password",
    "passwd",
    "pwd",
    "ssid",
    "wifi",
    "wi-fi",
    "cloud",
    "account",
    "email",
    "token",
    "secret",
    "serial",
    "imei",
    "uuid",
    "uid",
    "device id",
    "deviceid",
    "mac address",
    "bluetooth",
    "latitude",
    "longitude",
    "coordinate",
    "license",
    "plate",
  ];
  return sensitiveFragments.some((fragment) => combined.includes(fragment)) ||
    /-?\d{1,3}\.\d{4,}/.test(combined);
}

async function storeRecord(env, id, record, body) {
  const key = `feedback/${record.receivedAt.slice(0, 10)}/${id}.json`;

  if (env.FEEDBACK_BUCKET) {
    await env.FEEDBACK_BUCKET.put(key, body, {
      httpMetadata: { contentType: "application/json" },
    });
  }

  if (env.FEEDBACK_KV) {
    await env.FEEDBACK_KV.put(key, body);
  }
}

function hasStorageBinding(env) {
  return Boolean(env.FEEDBACK_BUCKET || env.FEEDBACK_KV);
}

function json(value, status = 200, request, env, extraHeaders = {}) {
  return new Response(JSON.stringify(value), {
    status,
    headers: {
      ...responseHeaders(request, env),
      ...extraHeaders,
    },
  });
}

function responseHeaders(request, env) {
  return {
    "Access-Control-Allow-Origin": allowedOrigin(request, env),
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Access-Control-Allow-Headers": "Content-Type",
    "Access-Control-Max-Age": "86400",
    "Cache-Control": "no-store",
    "Content-Type": "application/json; charset=utf-8",
    "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff",
  };
}

function configuredOrigins(env) {
  return String(env.ALLOWED_ORIGINS || "").split(",").map((value) => value.trim()).filter(Boolean);
}

function originPermitted(request, env) {
  const origin = request?.headers?.get("Origin");
  return origin === null || origin === undefined || configuredOrigins(env).includes(origin);
}

function allowedOrigin(request, env) {
  const origin = request?.headers?.get("Origin") || "";
  const configured = String(env.ALLOWED_ORIGINS || "")
    .split(",")
    .map((value) => value.trim())
    .filter(Boolean);

  if (configured.length === 0) {
    return "*";
  }

  return configured.includes(origin) ? origin : configured[0];
}

export {
  originPermitted,
  validateFeedback,
  sanitizeFeedback,
  sanitizeScan,
  sanitizePath,
  safePathList,
  isSensitiveSettingPair,
  isSafeSettingPair,
  clientFingerprint,
  rateLimitClientKey,
};
