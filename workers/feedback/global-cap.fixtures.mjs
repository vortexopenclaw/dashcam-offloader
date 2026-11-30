// Test inputs shaped the way the desktop app builds them
// (Sources/DashcamOffloaderApp/TransferViewModel.swift makeFeedbackScanSnapshot, Models.swift FeedbackSubmission).
// Swift's JSONEncoder writes every non-optional field and leaves out nil optionals.

const pad = (n, width) => String(n).padStart(width, "0");
const clipName = (n, suffix = "F", stem = "") => `2026_1114_${pad(100000 + n, 6)}_${pad(n, 6)}${stem}${suffix}.MP4`;

export function realisticSubmission() {
  const folders = ["DCIM/Movie", "DCIM/Movie/RO", "DCIM/Movie/Parking", "DCIM/Photo"];
  const names = Array.from({ length: 24 }, (_, n) => clipName(n, n % 2 ? "R" : "F"));
  return {
    kind: "training",
    message: "Front and rear camera, parking mode is set to low bitrate. Photos are from the manual button.",
    contact: "owner@example.com",
    appVersion: "0.1.44 213 76f37b9",
    createdAt: "2026-11-29T18:04:11Z",
    training: { manufacturer: "VIOFO", model: "A229 Pro", channelSetup: "2CH front/rear", notes: "Hardwired, firmware from October." },
    scan: {
      volumeName: "",
      identifiedCamera: { manufacturer: "VIOFO", model: "A229 Pro", evidence: [], isSupported: true },
      selectedProfileID: "viofo-a229-pro",
      selectedProfileName: "VIOFO A229 Pro",
      scannedFiles: 1312,
      copyableItems: 1290,
      excludedItems: 22,
      categoryCounts: { Driving: 980, Parking: 250, Protected: 40, Photos: 20 },
      modeCounts: { Driving: 980, "Parking Low Bitrate": 250, Protected: 40, Photo: 20 },
      displayModeCounts: { Driving: 980, "Parking Low Bitrate": 250, Protected: 40, Photo: 20 },
      outputCategoryCounts: { Driving: 980, Parking: 250, Protected: 40, Photos: 20 },
      channelCounts: { front: 655, rear: 635 },
      extensionCounts: { mp4: 1270, jpg: 20, txt: 2, "[none]": 3, log: 16, "[other]": 1 },
      mediaExtensionCounts: { mp4: 1270, jpg: 20 },
      unrecognizedExtensionCounts: { "[none]": 3, "[other]": 1 },
      timestampSourceCounts: { filename: 1288, filesystemModified: 2 },
      suspiciousTimestampItems: 2,
      inferredParkingPatternCounts: { continuous_low_bitrate: 250 },
      sampleRelativePaths: [],
      rootFolders: ["DCIM"],
      folderSamples: [],
      directorySummaries: [".", "DCIM", ...folders].map((path, n) => ({
        path, depth: path === "." ? 0 : path.split("/").length, childDirectoryCount: n < 2 ? 2 : 0,
        directFileCount: n * 100, directMediaFileCount: n * 99, directSupportFileCount: n,
        directHiddenFileCount: 0, directPlaceholderFileCount: 0, directTotalFileSizeBytes: n * 12345678901,
        extensionCounts: n < 2 ? {} : { mp4: n * 99, txt: n }, sampleFilenames: [],
      })),
      folderSummaries: folders.map((path, n) => ({
        path, fileCount: 300 + n, mediaFileCount: 300, supportFileCount: n, totalFileSizeBytes: 45000000000 + n,
        minFileSizeBytes: 1048576, maxFileSizeBytes: 402653184, extensionCounts: { mp4: 300, txt: n },
      })),
      filenameSamples: names,
      filenamePatternSummaries: [],
      filenameSequenceSummaries: [],
      supportFileSamples: [],
      ignoredSupportFileSamples: [],
      clipGroupSummaries: [],
      videoSpecSamples: [],
      videoSpecSummaries: folders.slice(0, 3).flatMap((folder, f) => ["front", "rear"].map((channel, c) => ({
        folder, extensionLowercased: "mp4", mode: "Driving", displayMode: "Driving", outputCategory: "Driving",
        channel, fileCount: 200 + f, totalFileSizeBytes: 60000000000, minFileSizeBytes: 1000000, maxFileSizeBytes: 400000000,
        timestampSourceCounts: { filename: 200 + f }, sampleRelativePaths: [],
        sampleCodecs: ["H.265 / HEVC"], sampleResolutions: ["3840x2160"], sampleFrameRates: [30],
        sampleBitrateMin: 28000000, sampleBitrateMax: 31000000, sampleDurationMin: 59.9, sampleDurationMax: 60.1,
        storageRateSamples: [0, 1].map((k) => ({
          sourceIdentifier: `source-${f * 4 + c * 2 + k + 1}`, filename: names[f * 4 + c * 2 + k], folder,
          fileSizeBytes: 230000000 + k, durationSeconds: 60.033, width: 3840, height: 2160,
          nominalFrameRate: 29.97, videoBitrate: 30000000, codec: "H.265 / HEVC",
        })),
      }))),
      settingSnapshots: [{ relativePath: "", keys: ["resolution"], safeValues: { resolution: "3840x2160" } }],
      candidates: [{ profileID: "viofo-a229-pro", profileName: "VIOFO A229 Pro", score: 92, confidence: "high", evidence: [] }],
      scanDiagnostics: [{ stage: "detection", profileID: "viofo-a229-pro", profileName: "VIOFO A229 Pro", outcome: "matched", detail: "" }],
      mediaFileSamples: names.slice(0, 12).map((filename, n) => ({
        sourceIdentifier: `source-${n + 1}`, folder: folders[Math.floor(n / 4)], filename, mode: "Driving",
        outputCategory: "Driving", channel: n % 2 ? "rear" : "front", fileSizeBytes: 230000000 + (n % 2),
        permissionBits: 0o644, filesystemReadOnly: false, userImmutable: false, systemImmutable: false, volumeReadOnly: false,
      })),
      evidenceCounts: { inventoriedMedia: 1290, inventoriedVideos: 1270, measuredVideos: 12, retainedIdentities: 12,
        omittedIdentities: 1278, retainedMeasurements: 12, omittedMeasurements: 1258 },
      selectedProfileWasManuallyChosen: false,
    },
  };
}

// Every list at the largest size the app's own limits allow, with long values:
// 160 directory summaries, 80 folder summaries, 100 filename samples, 120 media samples,
// 120 video summaries sharing 64 measured files, 20 settings, 8 candidates, 40 diagnostics,
// discovery with 128 sources and 128 observations, a 12,000-character message.
// `extensionsPerFolder` distinct extensions in every folder and `nameBytes`-byte filenames.
export function largestAppSubmission({ extensionsPerFolder = 12, nameBytes = 60, deepPaths = false } = {}) {
  const exts = Array.from({ length: extensionsPerFolder }, (_, n) => (n === 0 ? "mp4" : `ext${pad(n, 3)}`));
  const extCounts = Object.fromEntries(exts.map((ext, n) => [ext, 100000 - n]));
  const tail = deepPaths ? "/motion_timelapse_rec/parking_rec/manual_rec/incabin_rec/normal_rec" : "";
  const folder = (n) => `DCIM/Movie/folder-${n + 1}${tail}`;
  const longName = (n) => clipName(n, "F", "x".repeat(Math.max(0, nameBytes - 30)));
  const names = Array.from({ length: 120 }, (_, n) => longName(n));
  const modes = { Driving: 4000, "Parking Low Bitrate": 3000, "Parking Motion Detection": 2000, "Parking Timelapse": 1000,
    Protected: 500, Emergency: 400, Manual: 300, Photo: 200, "Time Lapse": 100, Unknown: 50 };
  const channels = { front: 5000, rear: 4000, interior: 3000, telephoto: 2000, unknown: 100 };
  return {
    kind: "training",
    message: "m".repeat(12000),
    contact: "c".repeat(240),
    appVersion: "0.1.44 213 76f37b9",
    createdAt: "2026-11-29T18:04:11Z",
    training: { manufacturer: "M".repeat(1000), model: "D".repeat(1000), channelSetup: "C".repeat(1000), notes: "N".repeat(1000) },
    scan: {
      volumeName: "",
      identifiedCamera: { manufacturer: "VANTRUE", model: "N4 Pro S (3CH)", evidence: [], isSupported: true },
      selectedProfileID: "vantrue-n4-pro-s", selectedProfileName: "VANTRUE N4 Pro S",
      scannedFiles: 250000, copyableItems: 240000, excludedItems: 10000,
      categoryCounts: modes, modeCounts: modes, displayModeCounts: modes, outputCategoryCounts: modes,
      channelCounts: channels, extensionCounts: { ...extCounts, "[none]": 3, "[other]": 2 },
      mediaExtensionCounts: extCounts, unrecognizedExtensionCounts: extCounts,
      timestampSourceCounts: { filename: 200000, filesystemModified: 30000, filesystemCreated: 9000, none: 1000 },
      suspiciousTimestampItems: 1000,
      inferredParkingPatternCounts: { continuous_low_bitrate: 5, timelapse: 4, motion_detection: 3, impact_detection: 2, motion_or_impact: 1 },
      sampleRelativePaths: [], rootFolders: ["DCIM"], folderSamples: [],
      directorySummaries: Array.from({ length: 160 }, (_, n) => ({
        path: folder(n), depth: 3, childDirectoryCount: 12, directFileCount: 123456, directMediaFileCount: 123000,
        directSupportFileCount: 456, directHiddenFileCount: 12, directPlaceholderFileCount: 3,
        directTotalFileSizeBytes: 255999999999, extensionCounts: extCounts, sampleFilenames: [],
      })),
      folderSummaries: Array.from({ length: 80 }, (_, n) => ({
        path: folder(n), fileCount: 123456, mediaFileCount: 123000, supportFileCount: 456,
        totalFileSizeBytes: 255999999999, minFileSizeBytes: 1048576, maxFileSizeBytes: 4294967295, extensionCounts: extCounts,
      })),
      filenameSamples: names.slice(0, 100),
      filenamePatternSummaries: [], filenameSequenceSummaries: [], supportFileSamples: [], ignoredSupportFileSamples: [],
      clipGroupSummaries: [], videoSpecSamples: [],
      videoSpecSummaries: Array.from({ length: 120 }, (_, n) => ({
        folder: folder(n), extensionLowercased: "mp4", mode: "Parking Motion Detection", displayMode: "Parking Motion Detection",
        outputCategory: "Parking", channel: "telephoto", inferredParkingPattern: "continuous_low_bitrate",
        fileCount: 12345, totalFileSizeBytes: 255999999999, minFileSizeBytes: 1048576, maxFileSizeBytes: 4294967295,
        timestampSourceCounts: { filename: 9000, filesystemModified: 3000, filesystemCreated: 300, none: 45 },
        sampleRelativePaths: [], sampleCodecs: ["H.264", "H.265 / HEVC", "hvc1", "avc1"],
        sampleResolutions: ["3840x2160", "2560x1440", "1920x1080", "1280x720", "2592x1944", "2560x1600"],
        sampleFrameRates: [29.97, 30, 59.94, 60, 25, 24], sampleBitrateMin: 12345678, sampleBitrateMax: 98765432,
        sampleDurationMin: 59.966666, sampleDurationMax: 180.033333,
        // The app measures at most 64 files in one scan (CardLearningVideoSampler.maximumSamples).
        storageRateSamples: n < 64 ? [{ sourceIdentifier: `source-${n + 1}`, filename: names[n], folder: folder(n),
          fileSizeBytes: 402653184, durationSeconds: 180.033333, width: 3840, height: 2160,
          nominalFrameRate: 29.97003, videoBitrate: 98765432, codec: "H.265 / HEVC" }] : [],
      })),
      settingSnapshots: Array.from({ length: 20 }, () => ({ relativePath: "", keys: ["resolution"], safeValues: { resolution: "3840x2160" } })),
      candidates: Array.from({ length: 8 }, (_, n) => ({ profileID: `vantrue-n4-pro-s-${n}`, profileName: `VANTRUE N4 Pro S ${n}`, score: 90 - n, confidence: "medium", evidence: [] })),
      scanDiagnostics: Array.from({ length: 40 }, (_, n) => ({ stage: "profile matching", profileID: `vantrue-n4-pro-s-${n}`, profileName: `VANTRUE N4 Pro S ${n}`, outcome: "rejected by folder layout", detail: "" })),
      mediaFileSamples: names.map((filename, n) => ({
        sourceIdentifier: `source-${n + 1}`, folder: folder(n), filename, mode: "Parking Motion Detection",
        outputCategory: "Parking", channel: "telephoto", fileSizeBytes: 402653184, permissionBits: 0o644,
        filesystemReadOnly: false, userImmutable: false, systemImmutable: false, volumeReadOnly: false,
      })),
      evidenceCounts: { inventoriedMedia: 240000, inventoriedVideos: 239000, measuredVideos: 64, retainedIdentities: 120,
        omittedIdentities: 239880, retainedMeasurements: 64, omittedMeasurements: 238936 },
      discovery: {
        version: 1,
        sources: Array.from({ length: 128 }, (_, n) => ({ id: `support-${n + 1}`, format: "framed_json", encoding: "utf16le", sizeBytes: 65536 })),
        observations: Array.from({ length: 128 }, (_, n) => ({ sourceId: `support-${n + 1}`, field: "firmware", key: "firmware_version",
          value: "V1234.123456.123456_abcdefghijklmnopqrstuvwxyz012345", line: 1234567, record: 1234567, scope: "unbound" })),
        coverage: { inventoriedCandidates: 256, inspectedFiles: 128, uninspectedFiles: 128, retainedObservations: 128,
          omittedObservations: 1000, bytesRead: 4194304, limited: true, multipleModelValues: false,
          reasons: { file_limit: 128, observation_limit: 1000 } },
      },
      selectedProfileWasManuallyChosen: true,
    },
  };
}
