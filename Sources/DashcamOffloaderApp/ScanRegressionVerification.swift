import Foundation

/// Regression cases for confirmed scanner defects. Every case runs so one failure cannot hide another.
enum ScanRegressionVerification {
    static func run(profiles: [DashcamProfile]) -> Bool {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("scan-regression-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let cases: [(String, (URL, [DashcamProfile]) throws -> Bool)] = [
            ("CRLF metadata values", crlfMetadata),
            ("OSD pass keeps a metadata-confirmed model", osdKeepsMetadataModel),
            ("Wolfbox parking context ends with the parked session", wolfboxContextEnds),
            ("Wolfbox 5-minute driving loops are not time-lapse", wolfboxFiveMinuteLoops),
            ("source probe shares one item budget", probeBudget),
            ("GoPro numbered recordings are not loop chunks", goProOrdinaryRecordings),
        ]
        var passed = true
        for (index, (name, check)) in cases.enumerated() {
            do {
                let card = root.appendingPathComponent("\(index)", isDirectory: true)
                try fm.createDirectory(at: card, withIntermediateDirectories: true)
                if try check(card, profiles) { continue }
                print("SCAN REGRESSION VERIFY FAIL: \(name)")
            } catch {
                print("SCAN REGRESSION VERIFY FAIL: \(name): \(error.localizedDescription)")
            }
            passed = false
        }
        if passed { print("SCAN REGRESSION VERIFY PASS: \(cases.map(\.0).joined(separator: "; "))") }
        return passed
    }

    private static func put(_ card: URL, _ path: String, _ data: Data = Data(repeating: 1, count: 1024)) throws {
        let file = card.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    /// Swift reads CRLF as one Character, so line splitting must use isNewline.
    private static func crlfMetadata(_ card: URL, _ profiles: [DashcamProfile]) throws -> Bool {
        let scanner = CardScanner()
        for newline in ["\n", "\r\n", "\r"] {
            let raw = ["device: U3000", "SSID: PRIVATE-WIFI", "version: 1.00.03", ""].joined(separator: newline)
            guard scanner.firstVersionValue(in: raw, keys: ["device"]) == "U3000",
                  scanner.firstVersionValue(in: raw, keys: ["version"]) == "1.00.03" else { return false }
        }
        return true
    }

    private static func osdKeepsMetadataModel(_ card: URL, _ profiles: [DashcamProfile]) throws -> Bool {
        try put(card, "BlackVue/Config/version.bin", Data("[version]\nmodel=DR590X\nversion=1.0\n".utf8))
        for name in ["20260616_104100_NF.mp4", "20260616_104100_NR.mp4", "20260616_104200_EF.mp4"] {
            try put(card, "BlackVue/Record/\(name)")
        }
        let base = try CardScanner().scan(sourceURL: card, profiles: profiles)
        let osd = try CardScanner().scanWithOSD(sourceURL: card, profiles: profiles)
        guard base.identifiedCamera?.model == "DR590X", base.identifiedCamera?.isSupported == false,
              // The case is only meaningful when the OCR competition path actually ran.
              osd.diagnostics.contains(where: { $0.stage == "osd_ocr_gate" && $0.outcome == "running" }) else {
            print("SCAN REGRESSION fixture: \(String(describing: base.identifiedCamera)) \(osd.diagnostics.filter { $0.stage == "osd_ocr_gate" })")
            return false
        }
        return osd.identifiedCamera == base.identifiedCamera && osd.selectedProfile?.id == DashcamProfile.genericNewDashcam.id
    }

    private static func wolfboxModes(_ card: URL, normal: [String], emergency: [String]) throws -> [String: String] {
        for (folder, stamps) in [("norm", normal), ("emer", emergency)] {
            for stamp in stamps {
                try put(card, "front_\(folder)/\(stamp)_00_F.MP4")
                try put(card, "rear_\(folder)/\(stamp)_00_R.MP4")
            }
        }
        let clips = try CardScanner().scan(sourceURL: card, profiles: []).clips
        return Dictionary(clips.map { ($0.relativePath, $0.mode) }, uniquingKeysWith: { first, _ in first })
    }

    private static func wolfboxContextEnds(_ card: URL, _ profiles: [DashcamProfile]) throws -> Bool {
        let modes = try wolfboxModes(
            card,
            normal: ["2026_06_16_134614", "2026_06_16_141614", "2026_06_16_144614", "2026_06_16_151614",
                     "2026_06_16_152500", "2026_06_16_152600",
                     "2026_06_17_080000", "2026_06_17_080100", "2026_06_17_080200"],
            emergency: ["2026_06_16_150000", "2026_06_16_152000", "2026_06_16_152630", "2026_06_17_080130"]
        )
        return modes["front_norm/2026_06_16_151614_00_F.MP4"] == "parking_timelapse" &&
            modes["front_emer/2026_06_16_150000_00_F.MP4"] == "parking_impact_detection" &&
            modes["rear_emer/2026_06_16_152000_00_R.MP4"] == "parking_impact_detection" &&
            modes["front_emer/2026_06_16_152630_00_F.MP4"] == "driving_event" &&
            modes["front_emer/2026_06_17_080130_00_F.MP4"] == "driving_event"
    }

    /// The G900 loop setting offers 1, 3 or 5 minutes, so 5-minute drives start about 300 s apart.
    private static func wolfboxFiveMinuteLoops(_ card: URL, _ profiles: [DashcamProfile]) throws -> Bool {
        let modes = try wolfboxModes(
            card,
            normal: ["2026_06_16_100000", "2026_06_16_100500", "2026_06_16_101001", "2026_06_16_101501"],
            emergency: ["2026_06_16_101200"]
        )
        return !modes.isEmpty && !modes.values.contains { $0.hasPrefix("parking") }
    }

    private final class CountingFileManager: FileManager, @unchecked Sendable {
        var itemsListed = 0
        override func contentsOfDirectory(at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: FileManager.DirectoryEnumerationOptions = []) throws -> [URL] {
            let items = try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
            itemsListed += items.count
            return items
        }
    }

    private static func probeBudget(_ card: URL, _ profiles: [DashcamProfile]) throws -> Bool {
        // 15 x 15 x 15 empty folders: about 3,600 items, above the 2,000-item budget.
        for a in 0..<15 { for b in 0..<15 { for c in 0..<15 {
            try FileManager.default.createDirectory(at: card.appendingPathComponent("a\(a)/b\(b)/c\(c)"), withIntermediateDirectories: true)
        } } }
        let manager = CountingFileManager()
        guard !CardScanner(fileManager: manager).hasDashcamLikeEvidence(card), manager.itemsListed <= 2_100 else {
            print("SCAN REGRESSION probe listed \(manager.itemsListed) items")
            return false
        }
        try put(card, "a0/b0/clip.mp4")
        return CardScanner().hasDashcamLikeEvidence(card)
    }

    /// GX01nnnn is chapter 01 of recording nnnn; loop chunks use letters (GXAB9555).
    private static func goProOrdinaryRecordings(_ card: URL, _ profiles: [DashcamProfile]) throws -> Bool {
        try put(card, "MISC/version.txt", Data("{\"info version\":\"2.0\",\"camera type\":\"HERO9 Black\",\"firmware version\":\"HD9.01.01.72.00\"}".utf8))
        for sequence in 301...304 { try put(card, "DCIM/100GOPRO/GX01\(String(format: "%04d", sequence)).MP4") }
        for sequence in 9555...9558 { try put(card, "DCIM/100GOPRO/GXAB\(sequence).MP4") }
        let clips = try CardScanner().scan(sourceURL: card, profiles: profiles).clips
        return clips.filter { $0.filename.hasPrefix("GX01") && $0.mode == "regular_recording" }.count == 4 &&
            clips.filter { $0.filename.hasPrefix("GXAB") && $0.mode == "looping" }.count == 4
    }
}
