import Foundation

/// Synthetic fixtures only. No mounted card, private filenames, or network access.
enum NeolineVerification {
    static func run(profiles: [DashcamProfile]) -> Bool {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
            .appendingPathComponent("neoline-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        func fail(_ line: Int = #line) -> Bool { print("NEOLINE VERIFY FAIL at line \(line)"); return false }
        func hasNeolineHint(_ scan: ScanResult) -> Bool {
            scan.diagnostics.contains { $0.stage == "generic_card_shape_hint" && $0.detail.hasPrefix("Neoline ") }
        }
        do {
            guard let profile = profiles.first(where: { $0.id == "neoline-9300s" }),
                  profile.displayName == "Neoline X-COP 9300s",
                  profile.status == "manual_only",
                  profile.maxChannels == 1,
                  Set(profile.folders.map(\.path)) == ["Driving", "Event", "Parking"],
                  profile.folders.allSatisfy(\.importable) else { return fail() }
            // Canonical catalog name and legacy aliases resolve to one model.
            for alias in ["X-COP 9300s", "9300s", "X-COP9300s", "XCOP 9300s"] {
                guard KnownDashcamCatalog.exactModelMatch(manufacturer: "Neoline", modelText: alias)?.model == "X-COP 9300s" else { return fail() }
            }
            let selectorOK = MainActor.assumeIsolated { () -> Bool in
                let viewModel = TransferViewModel()
                viewModel.profiles = profiles
                let choices = viewModel.cameraModelsByBrand.first { $0.brand == "Neoline" }?.models ?? []
                return choices.count == 1 && choices.first?.model == "X-COP 9300s"
                    && choices.first?.profile?.id == "neoline-9300s" && choices.first?.isCatalogOnly == false
            }
            guard selectorOK else { return fail() }

            // Observed layout: Driving INF_ clips, empty Event/Parking, root support files, macOS sidecars.
            for folder in ["Driving", "Event", "Parking"] {
                try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            try Data(repeating: 7, count: 2048).write(to: root.appendingPathComponent("Driving/INF_20300101_120000.MP4"))
            try Data(repeating: 8, count: 2048).write(to: root.appendingPathComponent("Driving/INF_20300101_120100.MP4"))
            try Data([0x00, 0x05, 0x16, 0x07] + Array(repeating: 0, count: 4092)).write(to: root.appendingPathComponent("Driving/._INF_20300101_120000.MP4"))
            try Data(repeating: 0, count: 4096).write(to: root.appendingPathComponent("SUPPORT1"))

            let scanner = CardScanner()
            let scan = try scanner.scan(sourceURL: root, profiles: profiles, allowNestedCardRootDiscovery: false)
            // Shared family shape: no automatic exact model, Neoline hint, safe generic import of driving clips.
            guard scan.selectedProfile?.id == DashcamProfile.genericNewDashcam.id,
                  !scan.candidates.contains(where: { $0.profile.id == "neoline-9300s" }),
                  scan.identifiedCamera?.model != "X-COP 9300s",
                  hasNeolineHint(scan) else { return fail() }
            let genericVideos = scan.clips.filter { $0.excludedReason == nil && $0.filename.hasPrefix("INF_") }
            guard genericVideos.count == 2, genericVideos.allSatisfy({ $0.outputCategory == "Driving" }) else { return fail() }

            // Manual selection: profile semantics classify Driving INF_ clips as front driving.
            let manual = scanner.classify(files: scan.allFiles, sourceURL: root, profile: profile)
                .filter { $0.excludedReason == nil && $0.filename.hasPrefix("INF_") }
            guard manual.count == 2,
                  manual.allSatisfy({ $0.outputCategory == "Driving" && $0.channel == "front" }) else { return fail() }

            // Negative controls: no INF_ grammar, or no Driving folder, means no Neoline hint.
            try fm.moveItem(at: root.appendingPathComponent("Driving/INF_20300101_120000.MP4"),
                            to: root.appendingPathComponent("Driving/20300101_120000_0001.MP4"))
            try fm.moveItem(at: root.appendingPathComponent("Driving/INF_20300101_120100.MP4"),
                            to: root.appendingPathComponent("Driving/20300101_120100_0002.MP4"))
            guard !hasNeolineHint(try scanner.scan(sourceURL: root, profiles: profiles, allowNestedCardRootDiscovery: false)) else { return fail() }
            try fm.moveItem(at: root.appendingPathComponent("Driving/20300101_120000_0001.MP4"),
                            to: root.appendingPathComponent("Driving/INF_20300101_120000.MP4"))
            try fm.moveItem(at: root.appendingPathComponent("Driving"), to: root.appendingPathComponent("Normal"))
            let noDriving = try scanner.scan(sourceURL: root, profiles: profiles, allowNestedCardRootDiscovery: false)
            guard !hasNeolineHint(noDriving), noDriving.selectedProfile?.id != "neoline-9300s" else { return fail() }
            print("NEOLINE VERIFY PASS: X-COP 9300s selector and aliases, family-shape hint without exact identity, generic and manual front Driving classification, sidecar and grammar negatives")
            return true
        } catch {
            print("NEOLINE VERIFY FAIL: \(error)")
            return false
        }
    }
}
