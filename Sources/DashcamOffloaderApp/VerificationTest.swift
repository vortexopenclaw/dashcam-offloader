import Foundation

enum VerificationTest {
    static func verifyFilterSummaries() -> Bool {
        var summaryFilters = FilterState()
        summaryFilters.selectedModes = ["normal"]
        summaryFilters.selectedChannels = ["front"]
        func filterLines(_ modes: [String], _ channels: [String] = ["front", "rear"]) -> String {
            TransferFilterSummary.lines(filters: summaryFilters, hasVideos: true,
                hasPhotos: true, hasGPS: true, modes: modes, channels: channels).joined(separator: "\n")
        }
        let mixedSummary = filterLines(["normal", "time_lapse"])
        guard mixedSummary.contains("Videos included"),
              mixedSummary.contains("Photos excluded"), mixedSummary.contains("GPS logs excluded"),
              mixedSummary.contains("\(ClipItem.displayLabel(for: "normal")) included"),
              mixedSummary.contains("\(ClipItem.displayLabel(for: "time_lapse")) excluded"),
              mixedSummary.contains("Front included"), mixedSummary.contains("Rear excluded"),
              !mixedSummary.contains("Date range:") else {
            print("VERIFY FAIL: mixed active filter summary omitted selection/exclusion state")
            return false
        }
        summaryFilters.selectedModes = []
        guard filterLines(["time_lapse"]).contains("Videos excluded"),
              filterLines(["time_lapse"]).contains("\(ClipItem.displayLabel(for: "time_lapse")) excluded") else {
            print("VERIFY FAIL: time-lapse-only summary hid excluded footage")
            return false
        }
        summaryFilters.selectedModes = ["time_lapse"]
        summaryFilters.includePhotos = true
        summaryFilters.includeGPS = true
        summaryFilters.datePreset = .lastWeek
        guard filterLines(["time_lapse"]).contains("Videos included"),
              filterLines(["time_lapse"]).contains("Photos included"),
              filterLines(["time_lapse"]).contains("GPS logs included"),
              filterLines(["time_lapse"]).contains("Date range: Last week") else {
            print("VERIFY FAIL: active filter summary did not reflect changed selections")
            return false
        }
        summaryFilters.datePreset = .custom
        let customSummary = filterLines(["time_lapse"])
        guard customSummary.contains(summaryFilters.startDate.formatted(date: .abbreviated, time: .omitted)),
              customSummary.contains(summaryFilters.endDate.formatted(date: .abbreviated, time: .omitted)),
              customSummary.contains("Date range: Custom") else {
            print("VERIFY FAIL: custom date summary omitted selected boundaries")
            return false
        }
        print("VERIFY PASS: active filter summaries cover mixed, time-lapse-only, changed types/channels and date boundaries")
        return true
    }

    static func run() -> Bool {
        guard verifyFilterSummaries() else { return false }
        do {
            guard ScanSummary(sourcePath: "/Volumes/CARD").hasScan == false,
                  ScanSummary(sourcePath: "/Volumes/CARD", scannedFiles: 1).hasScan else {
                print("VERIFY FAIL: a selected card path was treated as a completed file scan")
                return false
            }
            // Older settings dominate the card, then two complete recordings
            // at a new setting are followed by a short stopped recording.
            var samplingClips: [ClipItem] = []
            for mode in ["continuous", "parking", "protected", "manual", "parking_motion_detection"] {
                for channel in ["front", "rear", "interior", "telephoto"] {
                    for index in 0..<103 {
                        let size: Int64 = index < 100 ? 402_653_184 : (index < 102 ? 243_269_632 : 42_074_112)
                        let path = "\(mode)/\(channel)-\(index).MP4"
                        samplingClips.append(ClipItem(sourceURL: URL(fileURLWithPath: "/synthetic/\(path)"),
                            relativePath: path, filename: "\(channel)-\(index).MP4", mode: mode,
                            channel: channel, timestamp: Date(timeIntervalSince1970: Double(index)),
                            size: size, extensionLowercased: "mp4"))
                    }
                }
            }
            let selected = CardLearningVideoSampler.select(samplingClips)
            guard selected.count == CardLearningVideoSampler.maximumSamples,
                  Set(selected.map(\.id)).count == selected.count,
                  CardLearningVideoSampler.select(samplingClips.reversed()).map(\.id) == selected.map(\.id),
                  Set(selected.map { "\($0.mode)|\($0.channel)" }).count == 20,
                  ["front", "rear", "interior", "telephoto"].allSatisfy({ channel in
                      selected.contains { $0.mode == "continuous" && $0.channel == channel && $0.size == 243_269_632 }
                      && selected.contains { $0.mode == "continuous" && $0.channel == channel && $0.size == 402_653_184 }
                  }), CardLearningVideoSampler.select([]).isEmpty else {
                print("VERIFY FAIL: bounded sampling missed recent complete recordings or starved a mode/channel")
                return false
            }
            // Equal file sizes with different durations must keep their own rates.
            let short = FeedbackStorageRateSample(fileSizeBytes: 120_000_000, durationSeconds: 30,
                                                  videoBitrate: 16_000_000)
            let long = FeedbackStorageRateSample(fileSizeBytes: 120_000_000, durationSeconds: 60)
            guard short?.storageBytesPerSecond == 4_000_000,
                  long?.storageBytesPerSecond == 2_000_000,
                  FeedbackStorageRateSample(fileSizeBytes: 1, durationSeconds: 0) == nil,
                  FeedbackStorageRateSample(fileSizeBytes: 1, durationSeconds: .infinity) == nil,
                  FeedbackStorageRateSample(fileSizeBytes: nil, durationSeconds: 60) == nil,
                  FeedbackStorageRateSample(fileSizeBytes: -1, durationSeconds: 60) == nil else {
                print("VERIFY FAIL: complete-file storage rates require valid paired measurements")
                return false
            }
            let storageJSON = try JSONEncoder().encode([short!, long!])
            let storageRoundTrip = try JSONDecoder().decode([FeedbackStorageRateSample].self, from: storageJSON)
            guard storageRoundTrip.map(\.storageBytesPerSecond) == [4_000_000, 2_000_000],
                  storageRoundTrip.first?.videoBitrate == 16_000_000 else {
                print("VERIFY FAIL: paired storage rates did not survive submission encoding")
                return false
            }
            let summaryJSON = """
            {"folder":"Private/Drive","extensionLowercased":"mp4","mode":"continuous",
             "fileCount":1,"totalFileSizeBytes":120000000,
             "firstTimestamp":"2026-10-01T00:00:00Z","sampleRelativePaths":["Private/Drive/clip.mp4"],
             "sampleCodecs":["H.264"],"sampleResolutions":["3840x2160"],"sampleFrameRates":[30],
             "storageRateSamples":[{"fileSizeBytes":120000000,"durationSeconds":30,"videoBitrate":16000000}]}
            """
            let summary = try JSONDecoder().decode(FeedbackVideoSpecSummary.self, from: Data(summaryJSON.utf8))
            let safeSummary = summary.forSubmission()
            let safeJSON = String(decoding: try JSONEncoder().encode(safeSummary), as: UTF8.self)
            guard safeSummary.folder == ".", safeSummary.firstTimestamp == nil,
                  safeSummary.sampleRelativePaths.isEmpty,
                  safeSummary.storageRateSamples?.first?.storageBytesPerSecond == 4_000_000,
                  safeSummary.storageRateSamples?.first?.videoBitrate == 16_000_000,
                  !safeJSON.contains("Private/Drive"), !safeJSON.contains("2026-10-01") else {
                print("VERIFY FAIL: feedback snapshot dropped paired rates or exposed source paths")
                return false
            }

            guard let profilesURL = ProfileStore.defaultProfilesDirectory() else {
                print("VERIFY FAIL: profiles directory not found")
                return false
            }

            let profiles = try ProfileStore(profilesDirectory: profilesURL).loadProfiles()
            guard profiles.contains(where: { $0.id == "vantrue-e1-pro" }) else {
                print("VERIFY FAIL: missing Vantrue E1 Pro profile")
                return false
            }
            guard profiles.contains(where: { $0.id == "vueroid-s1-4k-infinite" }) else {
                print("VERIFY FAIL: missing Vueroid S1 4K Infinite profile")
                return false
            }
            guard profiles.first(where: { $0.id == "70mai-x800" })?.maxChannels == 2,
                  profiles.contains(where: { $0.id == "70mai-4k-omni" }) == false else {
                print("VERIFY FAIL: 70mai 4K Omni X800 canonical profile or duplicate removal failed")
                return false
            }
            let currentBuild = AppBuildInfo(version: "0.1.0", build: "1", commit: "abc1234")
            let matchingManifest = AppUpdateManifest(
                version: "0.1.0",
                build: "abc1234",
                releaseName: nil,
                releaseNotes: nil,
                releaseNotesURL: nil,
                assetName: "Dashcam-Offloader-abc1234.zip",
                assetKey: "dashcam-offloader/releases/Dashcam-Offloader-abc1234.zip",
                downloadURL: URL(string: "https://example.com/download/latest")!,
                sha256: nil,
                minimumMacOSVersion: "14.0",
                publishedAt: nil,
                channel: "latest"
            )
            var newerManifest = matchingManifest
            newerManifest.version = "0.1.1"
            newerManifest.build = "def5678"
            var sameVersionDifferentBuild = matchingManifest
            sameVersionDifferentBuild.build = "def5678"
            var olderManifest = matchingManifest
            olderManifest.version = "0.0.9"
            guard !UpdateService.isUpdateAvailable(manifest: matchingManifest, currentBuild: currentBuild),
                  UpdateService.isUpdateAvailable(manifest: newerManifest, currentBuild: currentBuild),
                  !UpdateService.isUpdateAvailable(manifest: sameVersionDifferentBuild, currentBuild: currentBuild),
                  !UpdateService.isUpdateAvailable(manifest: olderManifest, currentBuild: currentBuild) else {
                print("VERIFY FAIL: update availability comparison is wrong")
                return false
            }
            guard UpdateService.manifestMatchesPackagedBuild(
                matchingManifest,
                bundleIdentifier: "com.vortexopenclaw.dashcam-offloader",
                currentBuild: currentBuild
            ), !UpdateService.manifestMatchesPackagedBuild(
                newerManifest,
                bundleIdentifier: "com.vortexopenclaw.dashcam-offloader",
                currentBuild: currentBuild
            ), !UpdateService.manifestMatchesPackagedBuild(
                matchingManifest,
                bundleIdentifier: "com.example.wrong-app",
                currentBuild: currentBuild
            ) else {
                print("VERIFY FAIL: release manifest/package identity comparison is wrong")
                return false
            }
            var headedReleaseNotesManifest = matchingManifest
            headedReleaseNotesManifest.releaseNotes = """
            ## What's New

            - Easier update notes.
            - Includes bug fixes.
            """
            guard headedReleaseNotesManifest.releaseNotesSummary == "- Easier update notes.\n- Includes bug fixes." else {
                print("VERIFY FAIL: release notes summary did not strip duplicate What's New heading")
                return false
            }
            guard (try? UpdateService.validateManifestSignature(matchingManifest)) == nil else {
                print("VERIFY FAIL: update manifest signature should be mandatory")
                return false
            }
            var mutableFieldManifest = matchingManifest
            mutableFieldManifest.sha256 = String(repeating: "a", count: 64)
            mutableFieldManifest.downloadURL = URL(string: "https://dashcam-offloader-updates.vortexradar.workers.dev/dashcam-offloader/download/latest")!
            mutableFieldManifest.releaseName = "Untrusted update name"
            mutableFieldManifest.releaseNotes = "Untrusted release notes"
            mutableFieldManifest.releaseNotesURL = URL(string: "https://example.com/phishing")
            let sanitizedManifest = try UpdateService.validatedManifestStructure(mutableFieldManifest)
            guard sanitizedManifest.displayName == "Dashcam Offloader 0.1.0 (abc1234)",
                  sanitizedManifest.assetName == "Dashcam-Offloader-abc1234.zip",
                  sanitizedManifest.releaseName == nil,
                  sanitizedManifest.releaseNotes == nil,
                  sanitizedManifest.releaseNotesURL == nil else {
                print("VERIFY FAIL: unsigned update manifest fields were trusted by the interface or staging path")
                return false
            }
            var unsafeDownloadManifest = mutableFieldManifest
            unsafeDownloadManifest.downloadURL = URL(string: "https://example.com/update.zip")!
            guard (try? UpdateService.validatedManifestStructure(unsafeDownloadManifest)) == nil else {
                print("VERIFY FAIL: update manifest accepted an unapproved download endpoint")
                return false
            }
            var malformedChecksumManifest = mutableFieldManifest
            malformedChecksumManifest.sha256 = "not-a-checksum"
            guard (try? UpdateService.validatedManifestStructure(malformedChecksumManifest)) == nil else {
                print("VERIFY FAIL: update manifest accepted a malformed checksum")
                return false
            }
            guard UpdateService.safeArchiveFilename("Dashcam-Offloader-abc1234.zip") == "Dashcam-Offloader-abc1234.zip",
                  UpdateService.safeArchiveFilename("../Dashcam-Offloader.zip") == nil,
                  UpdateService.safeArchiveFilename("nested/Dashcam-Offloader.zip") == nil,
                  UpdateService.safeArchiveFilename("Dashcam-Offloader.app") == nil else {
                print("VERIFY FAIL: update archive filename validation regressed")
                return false
            }
            let extractedUpdateRoot = URL(fileURLWithPath: "/tmp/dashcam-update/extracted", isDirectory: true)
            guard UpdateService.isContainedUpdateApp(
                URL(fileURLWithPath: "/tmp/dashcam-update/extracted/Dashcam Offloader.app", isDirectory: true),
                extractedRootURL: extractedUpdateRoot
            ), !UpdateService.isContainedUpdateApp(
                URL(fileURLWithPath: "/tmp/dashcam-update/extracted-escape/Dashcam Offloader.app", isDirectory: true),
                extractedRootURL: extractedUpdateRoot
            ) else {
                print("VERIFY FAIL: staged update containment validation regressed")
                return false
            }
            let stagedSignatureRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("dashcam-offloader-signature-verify-\(UUID().uuidString)", isDirectory: true)
            let stagedExtractedRoot = stagedSignatureRoot.appendingPathComponent("extracted", isDirectory: true)
            let stagedApp = stagedExtractedRoot.appendingPathComponent("Dashcam Offloader.app", isDirectory: true)
            let outsideApp = stagedSignatureRoot.appendingPathComponent("Outside.app", isDirectory: true)
            let linkedApp = stagedExtractedRoot.appendingPathComponent("Linked.app", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: stagedSignatureRoot) }
            let stagedContents = stagedApp.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: stagedContents, withIntermediateDirectories: true)
            let stagedInfo: [String: Any] = [
                "CFBundleIdentifier": "com.vortexopenclaw.dashcam-offloader",
                "CFBundleName": "Dashcam Offloader",
                "CFBundlePackageType": "APPL",
                "CFBundleShortVersionString": "0.1.2",
                "CFBundleVersion": "2",
                "DashcamOffloaderBuildCommit": "abc1234",
            ]
            let stagedInfoData = try PropertyListSerialization.data(
                fromPropertyList: stagedInfo,
                format: .xml,
                options: 0
            )
            try stagedInfoData.write(to: stagedContents.appendingPathComponent("Info.plist"))
            try FileManager.default.createDirectory(at: outsideApp, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: linkedApp, withDestinationURL: outsideApp)
            let acceptingCodesign: (String, [String]) throws -> (status: Int32, output: String) = { path, arguments in
                guard path == "/usr/bin/codesign",
                      arguments.contains("--deep"),
                      arguments.contains("--strict"),
                      !arguments.contains(where: { $0.hasPrefix("-R=") }),
                      arguments.last == stagedApp.path else {
                    return (1, "unexpected codesign invocation")
                }
                return (0, "valid")
            }
            try UpdateService.validateStagedApp(
                stagedApp,
                extractedRootURL: stagedExtractedRoot,
                expectedBundleIdentifier: "com.vortexopenclaw.dashcam-offloader",
                expectedVersion: "0.1.2",
                expectedBuild: "abc1234",
                codesignRunner: acceptingCodesign
            )
            guard (try? UpdateService.validateStagedApp(
                stagedApp,
                extractedRootURL: stagedExtractedRoot,
                expectedBundleIdentifier: "com.vortexopenclaw.dashcam-offloader",
                expectedVersion: "0.1.2",
                expectedBuild: "wrong-build",
                codesignRunner: acceptingCodesign
            )) == nil,
            (try? UpdateService.validateStagedApp(
                stagedApp,
                extractedRootURL: stagedExtractedRoot,
                expectedBundleIdentifier: "com.example.wrong-app",
                expectedVersion: "0.1.2",
                expectedBuild: "abc1234",
                codesignRunner: acceptingCodesign
            )) == nil,
            (try? UpdateService.validateStagedApp(
                stagedApp,
                extractedRootURL: stagedExtractedRoot,
                expectedBundleIdentifier: "com.vortexopenclaw.dashcam-offloader",
                expectedVersion: "9.9.9",
                expectedBuild: "abc1234",
                codesignRunner: acceptingCodesign
            )) == nil,
            (try? UpdateService.validateStagedApp(
                stagedApp,
                extractedRootURL: stagedExtractedRoot,
                expectedBundleIdentifier: "com.vortexopenclaw.dashcam-offloader",
                expectedVersion: "0.1.2",
                expectedBuild: "abc1234",
                codesignRunner: { _, _ in (1, "rejected") }
            )) == nil,
            (try? UpdateService.validateStagedApp(
                linkedApp,
                extractedRootURL: stagedExtractedRoot,
                expectedBundleIdentifier: "com.vortexopenclaw.dashcam-offloader",
                expectedVersion: "0.1.2",
                expectedBuild: "abc1234",
                codesignRunner: acceptingCodesign
            )) == nil else {
                print("VERIFY FAIL: staged update identity or integrity validation did not fail closed")
                return false
            }
            let destinationDefaultsName = "DashcamOffloaderVerify-\(UUID().uuidString)"
            guard let destinationDefaults = UserDefaults(suiteName: destinationDefaultsName) else {
                print("VERIFY FAIL: could not create isolated destination defaults")
                return false
            }
            defer { destinationDefaults.removePersistentDomain(forName: destinationDefaultsName) }
            let restoredDestinationRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("dashcam-offloader-restored-destination-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: restoredDestinationRoot) }
            try FileManager.default.createDirectory(at: restoredDestinationRoot, withIntermediateDirectories: true)
            destinationDefaults.set(restoredDestinationRoot.path, forKey: "DashcamOffloaderLastDownloadDestinationPath")
            guard TransferViewModel.restoredLastDownloadDestination(defaults: destinationDefaults)?.path == restoredDestinationRoot.standardizedFileURL.path else {
                print("VERIFY FAIL: last download destination did not restore an existing folder")
                return false
            }
            destinationDefaults.set(restoredDestinationRoot.appendingPathComponent("missing", isDirectory: true).path, forKey: "DashcamOffloaderLastDownloadDestinationPath")
            guard TransferViewModel.restoredLastDownloadDestination(defaults: destinationDefaults) == nil else {
                print("VERIFY FAIL: last download destination should ignore missing folders")
                return false
            }
            let installerScript = UpdateService.installerScript(
                stagedAppPath: "/tmp/Dashcam Offloader.app",
                currentAppPath: "/Users/example/Downloads/Dashcam Offloader.app",
                stagingRootPath: "/tmp/dashcam update",
                currentProcessID: 12345
            )
            guard installerScript.contains("while kill -0 \"$CURRENT_PID\""),
                  installerScript.contains("mv \"$CURRENT_APP\" \"$BACKUP_APP\""),
                  installerScript.contains("/usr/bin/ditto \"$STAGED_APP\" \"$CURRENT_APP\""),
                  installerScript.contains("/usr/bin/open -n \"$CURRENT_APP\"") else {
                print("VERIFY FAIL: update installer script does not replace and relaunch in place")
                return false
            }
            let normalInstallTarget = UpdateService.installTargetBundleURL(
                currentBundleURL: URL(fileURLWithPath: "/Users/example/Downloads/Dashcam Offloader.app"),
                bundleIdentifier: "com.vortexopenclaw.dashcam-offloader",
                fileExists: { ["/Users/example/Downloads", "/Users/example/Downloads/Dashcam Offloader.app"].contains($0) },
                isWritableDirectory: { $0 == "/Users/example/Downloads" },
                applicationURLForBundleIdentifier: { _ in URL(fileURLWithPath: "/Applications/Dashcam Offloader.app") }
            )
            guard normalInstallTarget?.path == "/Users/example/Downloads/Dashcam Offloader.app" else {
                print("VERIFY FAIL: update installer should prefer the current writable app bundle")
                return false
            }
            let translocatedInstallTarget = UpdateService.installTargetBundleURL(
                currentBundleURL: URL(fileURLWithPath: "/private/var/folders/example/AppTranslocation/12345/d/Dashcam Offloader.app"),
                bundleIdentifier: "com.vortexopenclaw.dashcam-offloader",
                fileExists: { ["/Applications", "/Applications/Dashcam Offloader.app"].contains($0) },
                isWritableDirectory: { $0 == "/Applications" },
                applicationURLForBundleIdentifier: { _ in URL(fileURLWithPath: "/Applications/Dashcam Offloader.app") }
            )
            guard translocatedInstallTarget?.path == "/Applications/Dashcam Offloader.app" else {
                print("VERIFY FAIL: update installer should resolve translocated apps to the original bundle")
                return false
            }
            let commandLineInstallTarget = UpdateService.installTargetBundleURL(
                currentBundleURL: URL(fileURLWithPath: "/Users/example/dashcam-offloader/.build/debug/DashcamOffloader"),
                bundleIdentifier: "com.vortexopenclaw.dashcam-offloader",
                fileExists: { ["/Applications", "/Applications/Dashcam Offloader.app"].contains($0) },
                isWritableDirectory: { $0 == "/Applications" },
                applicationURLForBundleIdentifier: { _ in URL(fileURLWithPath: "/Applications/Dashcam Offloader.app") }
            )
            guard commandLineInstallTarget == nil else {
                print("VERIFY FAIL: command-line builds should not update an installed app bundle")
                return false
            }
            let requiredDisplayNames = [
                "Blackvue Elite 9",
                "70mai M310",
                "Cansonic UltraDash Z3+ Standard Edition",
                "GoPro HERO / MAX Camera",
                "GoPro HERO9 Black",
                "Rove R2-4K Pro",
                "Vantrue N4 Pro S"
            ]
            for displayName in requiredDisplayNames {
                guard profiles.contains(where: { $0.displayName == displayName }) else {
                    print("VERIFY FAIL: missing display name \(displayName)")
                    return false
                }
            }
            guard ManufacturerDisplayFormatter.displayName(for: "BlackVue") == "Blackvue",
                  ManufacturerDisplayFormatter.displayName(for: "blackvue") == "Blackvue",
                  ManufacturerDisplayFormatter.displayName(for: "VIOFO") == "Viofo",
                  ManufacturerDisplayFormatter.displayName(for: "DJI") == "DJI",
                  IdentifiedCamera(manufacturer: "BlackVue", model: "Elite 9", evidence: [], isSupported: true).displayName == "Blackvue Elite 9" else {
                print("VERIFY FAIL: manufacturer display casing regression")
                return false
            }
            guard let detectedBlackVueProfile = profiles.first(where: { $0.id == "blackvue-dr770x-box" }),
                  let manuallySelectedViofoProfile = profiles.first(where: { $0.id == "viofo-a229-pro" }) else {
                print("VERIFY FAIL: selector regression fixtures require BlackVue and VIOFO profiles")
                return false
            }
            let explicitBrandAfterDetection = CameraSelectionPresentation.activeBrand(
                explicitBrand: "Viofo",
                catalogBrand: nil,
                selectedProfile: detectedBlackVueProfile,
                identifiedCamera: IdentifiedCamera(
                    manufacturer: "BlackVue",
                    model: "DR770X Box",
                    evidence: [],
                    isSupported: true
                ),
                availableBrands: ["Blackvue", "Viofo"]
            )
            guard explicitBrandAfterDetection == "Viofo" else {
                print("VERIFY FAIL: explicit brand selection did not override the previously detected camera")
                return false
            }
            guard TransferViewModel.profileAfterCompletedScan(
                detectedProfile: detectedBlackVueProfile,
                currentProfile: manuallySelectedViofoProfile,
                profileRevisionAtScanStart: 4,
                currentProfileRevision: 5
            )?.id == manuallySelectedViofoProfile.id,
            TransferViewModel.profileAfterCompletedScan(
                detectedProfile: detectedBlackVueProfile,
                currentProfile: manuallySelectedViofoProfile,
                profileRevisionAtScanStart: 5,
                currentProfileRevision: 5
            )?.id == detectedBlackVueProfile.id else {
                print("VERIFY FAIL: scan completion did not preserve a newer manual camera selection")
                return false
            }
            guard ImportMode.dashcamFootage.displayName == "Dashcam Footage",
                  ImportMode.dashcamFootage.systemImage == "externaldrive",
                  ImportMode.regularVideo.displayName == "Regular Video",
                  ImportMode.regularVideo.systemImage == "folder",
                  ImportMode.regularVideo.sourcePickerTitle == "Choose regular video folder" else {
                print("VERIFY FAIL: regular-video import mode labels regressed")
                return false
            }
            guard let n4ProSProfile = profiles.first(where: { $0.id == "vantrue-n4-pro-s" }),
                  n4ProSProfile.channels["A"] == "front",
                  n4ProSProfile.channels["B"] == "interior",
                  n4ProSProfile.channels["C"] == "rear" else {
                print("VERIFY FAIL: Vantrue N4 Pro S profile did not load A/B/C channel labels")
                return false
            }
            guard KnownDashcamCatalog.models.count >= 180,
                  KnownDashcamCatalog.exactVolumeLabelMatch("N4 Pro S")?.model == "N4 Pro S",
                  KnownDashcamCatalog.exactVolumeLabelMatch("Nexus 4 Pro S")?.model == "N4 Pro S",
                  KnownDashcamCatalog.exactVolumeLabelMatch("E360 ACE")?.channelRoles == ["panoramic_front", "rear"],
                  KnownDashcamCatalog.exactVolumeLabelMatch("4K Omni")?.model == "4K Omni X800",
                  KnownDashcamCatalog.exactVolumeLabelMatch("70MAI_X800")?.model == "4K Omni X800",
                  KnownDashcamCatalog.exactVolumeLabelMatch("Dash Cam Omni")?.model == "X200",
                  KnownDashcamCatalog.exactVolumeLabelMatch("ELITE 10")?.model == "Elite 10",
                  KnownDashcamCatalog.exactBlackVueModelMention("model = ELITE 10 v1.000(rev100)")?.model == "Elite 10",
                  KnownDashcamCatalog.exactModelMention("Device Name:U3000PRO", manufacturer: "Thinkware")?.model == "U3000 Pro",
                  KnownDashcamCatalog.exactModelMention("E1PRO_Settings.ini", manufacturer: "Vantrue")?.model == "E1 Pro",
                  KnownDashcamCatalog.exactModelMention("systemKind=\"ILCE-7M3\"", manufacturer: "Sony")?.model == "A7 III",
                  KnownDashcamCatalog.exactModelMention("model=S1 4K", manufacturer: "Vueroid")?.model == "S1 4K Infinite",
                  KnownDashcamCatalog.exactVolumeLabelMatch("NO NAME") == nil,
                  KnownDashcamCatalog.exactVolumeLabelMatch("Untitled") == nil,
                  KnownDashcamCatalog.exactVolumeLabelMatch("BLACKVUE") == nil,
                  KnownDashcamCatalog.exactVolumeLabelMatch("TeslaCam") == nil,
                  KnownDashcamCatalog.exactVolumeLabelMatch("S1-4K") == nil,
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "Tesla", modelText: "TeslaCam 6-Camera")?.channelRoles == ["front", "rear", "left_repeater", "right_repeater", "left_pillar", "right_pillar"],
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "Tesla", modelText: "TeslaCam 4-Camera")?.channelRoles == ["front", "rear", "left_repeater", "right_repeater"],
                  KnownDashcamCatalog.exactVolumeLabelMatch("F17 Plus")?.channels == 4,
                  KnownDashcamCatalog.exactVolumeLabelMatch("F17 Plus")?.channelSensors["front"] == "Sony IMX675",
                  KnownDashcamCatalog.exactVolumeLabelMatch("F17 Elite")?.channelSensors["interior"] == "Sony IMX307 STARVIS",
                  KnownDashcamCatalog.exactVolumeLabelMatch("VC70")?.channelSensors["rear"] == "OmniVision OS04J10",
                  KnownDashcamCatalog.exactVolumeLabelMatch("F77")?.channelSensors["front"] == "Sony IMX678",
                  KnownDashcamCatalog.exactVolumeLabelMatch("F77")?.sensorNotes.contains("eMMC") == true,
                  KnownDashcamCatalog.exactVolumeLabelMatch("VS10 4G LTE")?.channelResolutions["front"] == "2K",
                  KnownDashcamCatalog.exactVolumeLabelMatch("F7NT")?.model == "F7NT",
                  KnownDashcamCatalog.exactVolumeLabelMatch("VP40")?.channelResolutions["left"] == "1080p",
                  KnownDashcamCatalog.exactVolumeLabelMatch("G900 TriPro Bumper")?.channelRoles == ["front", "rear", "bumper"],
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "Wolfbox", modelText: "G900 TriPro")?.model == "G900 TriPro",
                  KnownDashcamCatalog.exactModelMention("model=G900 Pro", manufacturer: "Wolfbox")?.model == "G900 Pro",
                  KnownDashcamCatalog.exactModelMention("model=G900 Pro", manufacturer: "Wolfbox")?.channelSensors["front"] == "Sony STARVIS 2 IMX678",
                  KnownDashcamCatalog.exactVolumeLabelMatch("G850Pro")?.model == "G850 Pro",
                  KnownDashcamCatalog.exactVolumeLabelMatch("G850Pro")?.channelResolutions["rear"] == "2K",
                  KnownDashcamCatalog.exactVolumeLabelMatch("G840H")?.parkingModes.contains("reverse parking guide lines") == true,
                  KnownDashcamCatalog.exactModelMention("model=S1 Ultra", manufacturer: "Miofive")?.model == "S1 Ultra",
                  KnownDashcamCatalog.exactModelMention("model=S1 Ultra", manufacturer: "Miofive")?.channelResolutions["rear"] == "4K",
                  KnownDashcamCatalog.exactModelMention("model=S1 Pro", manufacturer: "Miofive")?.model == "S1 Pro",
                  KnownDashcamCatalog.exactModelMention("model=S1 E", manufacturer: "Miofive")?.model == "S1 E",
                  KnownDashcamCatalog.exactModelMention("model=MF02", manufacturer: "Miofive")?.channelResolutions["rear"] == "2K",
                  KnownDashcamCatalog.exactVolumeLabelMatch("HERO9 Black")?.manufacturer == "GoPro",
                  KnownDashcamCatalog.exactVolumeLabelMatch("Hero 9 Black")?.parkingModes.contains("looping 5/20/60/120 minutes/max") == true,
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "GoPro", modelText: "MISSION 1")?.channelSensors["primary"] == "1-inch",
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "GoPro", modelText: "MISSION 1 PRO")?.channelResolutions["primary"] == "8K60, 8K Open Gate 30, 4K240, 1080p480, 1440p480",
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "GoPro", modelText: "Mission 1 Pro ILS")?.parkingModes.contains("endurance") == true,
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "GoPro", modelText: "HERO13 Creator Edition")?.model == "HERO13 Black Creator Edition",
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "GoPro", modelText: "HERO13 Ultra Wide Edition")?.model == "HERO13 Black Ultra Wide Edition",
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "GoPro", modelText: "LIT HERO")?.channelResolutions["primary"] == "4K60, 4:3 video, photo",
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "GoPro", modelText: "HERO12 Black")?.channelResolutions["primary"] == "5.3K60, 4K120, 2.7K240",
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "GoPro", modelText: "HERO")?.channelResolutions["primary"] == "4K30, 2.7K60, 1080p60",
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "GoPro", modelText: "MAX2")?.channelRoles == ["360_primary"],
                  KnownDashcamCatalog.exactModelMention("model=ARC800", manufacturer: "Thinkware")?.channelResolutions["front"] == "4K30, QHD30, QHD60",
                  KnownDashcamCatalog.exactModelMention("model=ARC700", manufacturer: "Thinkware")?.channelResolutions["front"] == "4K30, QHD45",
                  KnownDashcamCatalog.exactModelMention("model=ARC900", manufacturer: "Thinkware")?.channelResolutions["rear"] == "QHD30, FHD60",
                  KnownDashcamCatalog.exactModelMention("Device Name: F200PRO", manufacturer: "Thinkware")?.model == "F200 Pro",
                  KnownDashcamCatalog.exactModelMention("model=QN200LX", manufacturer: "Thinkware")?.model == "QN200",
                  KnownDashcamCatalog.exactModelMention("model=F70PRO", manufacturer: "Thinkware")?.channelResolutions["front"] == "FHD 1080p",
                  KnownDashcamCatalog.exactModelMention("FWA329TW.bin", manufacturer: "VIOFO")?.model == "A329TW",
                  KnownDashcamCatalog.exactModelMention("DR970X-2CH LTE Plus II", manufacturer: "BlackVue")?.model == "DR970X 2CH LTE Plus II",
                  KnownDashcamCatalog.exactModelMention("S1PROMAX_Setting.exe", manufacturer: "Vantrue")?.model == "S1 Pro Max",
                  KnownDashcamCatalog.exactModelMention("Device=N1PRO", manufacturer: "Vantrue")?.model == "N1 Pro",
                  KnownDashcamCatalog.exactModelMatch(manufacturer: "GoPro", modelText: "MAX2")?.channelResolutions["360_primary"]?.contains("4K100 360") == true else {
                print("VERIFY FAIL: internal known dashcam catalog missing expected aliases or channel hints")
                return false
            }
            let supportedCameraTechnicalDetails = MainActor.assumeIsolated { () -> KnownDashcamModel? in
                let viewModel = TransferViewModel()
                viewModel.profiles = profiles
                return viewModel.cameraModelsByBrand
                    .first(where: { $0.brand == "Thinkware" })?
                    .models.first(where: { $0.model == "ARC 800" })?
                    .knownModel
            }
            guard supportedCameraTechnicalDetails?.channels == 2,
                  supportedCameraTechnicalDetails?.channelRoles == ["front", "rear"],
                  supportedCameraTechnicalDetails?.channelResolutions["front"] == "4K30, QHD30, QHD60",
                  supportedCameraTechnicalDetails?.channelResolutions["rear"] == "FHD30" else {
                print("VERIFY FAIL: a supported camera choice did not retain its structured technical details")
                return false
            }
            let missingCatalogChoices = MainActor.assumeIsolated { () -> [String] in
                let viewModel = TransferViewModel()
                viewModel.profiles = profiles
                return KnownDashcamCatalog.models.compactMap { knownModel in
                    let brand = ManufacturerDisplayFormatter.displayName(for: knownModel.manufacturer)
                    let choices = viewModel.cameraModelsByBrand.first { $0.brand == brand }?.models ?? []
                    return choices.contains(where: { $0.model == knownModel.model })
                        ? nil
                        : knownModel.displayName
                }
            }
            guard missingCatalogChoices.isEmpty else {
                print("VERIFY FAIL: researched catalog models missing from the manual picker: \(missingCatalogChoices)")
                return false
            }
            let vantruePickerModels = MainActor.assumeIsolated { () -> [String] in
                let viewModel = TransferViewModel()
                viewModel.profiles = profiles
                return viewModel.cameraModelsByBrand.first { $0.brand == "Vantrue" }?.models.map(\.model) ?? []
            }
            guard ObservedChannelVerification.run(profiles: profiles),
                  DDPAIZ100Verification.run(profiles: profiles),
                  DDPAIMini3XVerification.run(profiles: profiles),
                  NeolineVerification.run(profiles: profiles),
                  ReservedSlotVerification.run(profiles: profiles),
                  SeventyMaiTimestampVerification.run(),
                  SizeSumVerification.run(),
                  Z100StampVerification.run(profiles: profiles),
                  VantrueNamingVerification.run(vantruePickerModels: vantruePickerModels),
                  VantrueIdentityVerification.run(profiles: profiles),
                  ScanRegressionVerification.run(profiles: profiles) else { return false }
            guard let s1QHDModel = KnownDashcamCatalog.models.first(where: {
                $0.manufacturer == "Vueroid" && $0.model == "S1 QHD Infinite"
            }),
                  s1QHDModel.channelResolutions["front"] == "2560x1440",
                  s1QHDModel.channelResolutions["interior"] == "1920x1080",
                  s1QHDModel.channelResolutions["rear"] == "2560x1440",
                  s1QHDModel.parkingModes.contains("time-lapse") else {
                print("VERIFY FAIL: S1 QHD catalog facts do not match the four submitted card scans")
                return false
            }
            let s1QHDLearningPrefill = MainActor.assumeIsolated { () -> ((manufacturer: String, model: String)?, (count: Int, description: String)) in
                let viewModel = TransferViewModel()
                viewModel.selectedProfile = .genericNewDashcam
                viewModel.identifiedCamera = IdentifiedCamera(
                    manufacturer: "Vueroid",
                    model: "S1 QHD Infinite",
                    evidence: ["CONFIG/config.bin model S1-QHD-INFINITE"],
                    isSupported: false
                )
                viewModel.clips = [
                    ClipItem(
                        sourceURL: URL(fileURLWithPath: "/tmp/S1-QHD/INF/20260908_120000_INF_F_N.mp4"),
                        relativePath: "INF/20260908_120000_INF_F_N.mp4",
                        filename: "20260908_120000_INF_F_N.mp4",
                        mode: "continuous",
                        channel: "front",
                        timestamp: nil,
                        size: 1_024,
                        extensionLowercased: "mp4",
                        excludedReason: nil
                    )
                ]
                return (viewModel.inferredLearningCameraIdentity, viewModel.inferredLearningChannelSetup)
            }
            guard s1QHDLearningPrefill.0?.manufacturer == "Vueroid",
                  s1QHDLearningPrefill.0?.model == "S1 QHD Infinite",
                  s1QHDLearningPrefill.1.count == 1,
                  s1QHDLearningPrefill.1.description == "Front" else {
                print("VERIFY FAIL: identified Vueroid S1 QHD did not preserve its model and observed 1CH setup")
                return false
            }
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("dashcam-offloader-verify-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: temp) }

            let source = temp.appendingPathComponent("source", isDirectory: true)
            let destination = temp.appendingPathComponent("destination", isDirectory: true)
            try FileManager.default.createDirectory(at: source.appendingPathComponent("GPS", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: source.appendingPathComponent("Normal", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: source.appendingPathComponent("Parking", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: source.appendingPathComponent("Photo", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

            let healthSource = temp.appendingPathComponent("health", isDirectory: true)
            try FileManager.default.createDirectory(at: healthSource, withIntermediateDirectories: true)
            let emptyVideo = healthSource.appendingPathComponent("empty.mp4")
            let malformedVideo = healthSource.appendingPathComponent("malformed.mp4")
            try Data().write(to: emptyVideo)
            try Data(repeating: 0x7f, count: 2_048).write(to: malformedVideo)
            let corruptReport = CardHealthAnalyzer().analyze(clips: [
                ClipItem(
                    sourceURL: emptyVideo,
                    relativePath: "health/empty.mp4",
                    filename: "empty.mp4",
                    mode: "continuous",
                    channel: "front",
                    timestamp: nil,
                    size: 0,
                    extensionLowercased: "mp4",
                    excludedReason: nil
                ),
                ClipItem(
                    sourceURL: malformedVideo,
                    relativePath: "health/malformed.mp4",
                    filename: "malformed.mp4",
                    mode: "continuous",
                    channel: "front",
                    timestamp: nil,
                    size: 2_048,
                    extensionLowercased: "mp4",
                    excludedReason: nil
                )
            ])
            guard corruptReport.didComplete,
                  corruptReport.issues.contains(where: {
                      $0.kind == .emptyVideo && $0.detail.contains("empty.mp4")
                  }),
                  corruptReport.issues.contains(where: {
                      $0.kind == .unreadableVideo && $0.detail.contains("malformed.mp4")
                  }) else {
                print("VERIFY FAIL: card health did not detect empty and malformed video files")
                return false
            }

            let baseTimestamp = Date(timeIntervalSince1970: 1_767_225_600)
            var synchronizedClips: [ClipItem] = []
            for index in 0..<4 {
                let timestamp = baseTimestamp.addingTimeInterval(Double(index * 60))
                for channel in (index == 3 ? ["front"] : ["front", "rear"]) {
                    var clip = ClipItem(
                        sourceURL: healthSource.appendingPathComponent("\(index)-\(channel).mp4"),
                        relativePath: "health/\(index)-\(channel).mp4",
                        filename: "\(index)-\(channel).mp4",
                        mode: "continuous",
                        channel: channel,
                        timestamp: timestamp,
                        size: 2_048,
                        extensionLowercased: "mp4",
                        excludedReason: nil
                    )
                    clip.timestampSource = .filename
                    synchronizedClips.append(clip)
                }
            }
            let channelIssues = CardHealthAnalyzer().missingChannelIssues(in: synchronizedClips)
            guard channelIssues.count == 1,
                  channelIssues.first?.kind == .missingChannel,
                  channelIssues.first?.title == "Potential unmatched Rear channel",
                  channelIssues.first?.affectedFileCount == 1 else {
                print("VERIFY FAIL: card health did not isolate the missing rear-camera group")
                return false
            }

            guard let unmatched = channelIssues.first?.unmatchedGroups.first,
                  unmatched.timestamp == baseTimestamp.addingTimeInterval(180),
                  unmatched.mode == "continuous", unmatched.unmatchedChannel == "Rear",
                  unmatched.presentFiles.map(\.relativePath) == ["health/3-front.mp4"] else {
                print("VERIFY FAIL: unmatched channel evidence did not retain exact timestamp/mode/present path")
                return false
            }
            // Preserve the exact-second/mode heuristic: an offset or differently
            // classified counterpart is not silently merged into the group.
            var offsetClips = synchronizedClips
            var offsetRear = synchronizedClips[1]
            offsetRear.timestamp = baseTimestamp.addingTimeInterval(181)
            offsetRear.filename = "offset-rear.mp4"
            offsetRear.relativePath = "Parking/offset-rear.mp4"
            offsetClips.append(offsetRear)
            let offsetIssues = CardHealthAnalyzer().missingChannelIssues(in: offsetClips)
            guard offsetIssues.count == 2,
                  offsetIssues.first(where: { $0.title.contains("Front") })?.unmatchedGroups.first?.timestamp == baseTimestamp.addingTimeInterval(181),
                  offsetIssues.first(where: { $0.title.contains("Rear") })?.unmatchedGroups.first?.timestamp == baseTimestamp.addingTimeInterval(180) else {
                print("VERIFY FAIL: exact-second offset evidence was merged or mislabeled")
                return false
            }
            offsetRear.timestamp = baseTimestamp.addingTimeInterval(180)
            offsetRear.mode = "protected"
            let separateModeIssues = CardHealthAnalyzer().missingChannelIssues(in: synchronizedClips + [offsetRear])
            guard separateModeIssues == channelIssues else {
                print("VERIFY FAIL: mode-separated counterpart changed existing grouping heuristic")
                return false
            }
            // Six distinct modes exceed the old five-issue preview.
            var manyModeClips: [ClipItem] = []
            for modeIndex in 0..<6 {
                manyModeClips += synchronizedClips.map { clip in
                    var copy = clip
                    copy.mode = "fixture_\(modeIndex)"
                    return copy
                }
            }
            let manyIssues = CardHealthAnalyzer().missingChannelIssues(in: manyModeClips)
            guard manyIssues.count == 6, manyIssues.allSatisfy({ $0.unmatchedGroups.count == 1 }) else {
                print("VERIFY FAIL: full issue list truncated")
                return false
            }
            var fileFixtures: [ClipItem] = []
            for index in 0..<7 {
                for isEmpty in [true, false] {
                    let filename = "fixture-\(index)-\(isEmpty).mp4"
                    let url = healthSource.appendingPathComponent(filename)
                    try (isEmpty ? Data() : Data(repeating: 0x7f, count: 128)).write(to: url)
                    fileFixtures.append(ClipItem(sourceURL: url, relativePath: filename,
                        filename: filename, mode: "fixture", channel: "front", timestamp: nil,
                        size: isEmpty ? 0 : 128, extensionLowercased: "mp4", excludedReason: nil))
                }
            }
            var fullReport = CardHealthAnalyzer().analyze(clips: fileFixtures, sourceRoot: healthSource)
            guard fullReport.issues.count == 2, fullReport.issues.allSatisfy({ $0.files.count == 7 }),
                  fileFixtures.allSatisfy({ fullReport.fullText.contains($0.filename) }) else {
                print("VERIFY FAIL: complete empty/unreadable evidence truncated beyond three filenames")
                return false
            }
            var searchIssue = manyIssues[0]
            var anotherGroup = searchIssue.unmatchedGroups[0]
            anotherGroup.timestamp = anotherGroup.timestamp.addingTimeInterval(60)
            anotherGroup.presentFiles[0].relativePath = "health/other-group.mp4"
            searchIssue.unmatchedGroups.append(anotherGroup)
            guard searchIssue.evidence(matching: "3-front.mp4")?.unmatchedGroups.count == 1,
                  searchIssue.evidence(matching: "other-group.mp4")?.unmatchedGroups.count == 1,
                  searchIssue.evidence(matching: searchIssue.title)?.unmatchedGroups.count == 2,
                  searchIssue.evidence(matching: "nonexistent-fixture") == nil,
                  fullReport.issues[0].evidence(matching: fullReport.issues[0].files[0].filename)?.files.count == 1,
                  searchIssue.unmatchedGroups.count == 2,
                  channelIssues.first?.alertSummary == "Rear: 1 unmatched Continuous timestamp group.",
                  !fullReport.issues[0].alertSummary.contains(fileFixtures[0].filename) else {
                print("VERIFY FAIL: card-health search did not narrow evidence or mutated the full report")
                return false
            }
            fullReport.issues += manyIssues
            let reportURL = destination.appendingPathComponent("health-report.txt")
            try fullReport.save(to: reportURL)
            guard try String(contentsOf: reportURL, encoding: .utf8) == fullReport.fullText,
                  manyIssues.allSatisfy({ fullReport.fullText.contains($0.reportText) }),
                  fullReport.revealableURL(for: fullReport.issues[0].files[0]) != nil else {
                print("VERIFY FAIL: report save/reveal evidence mismatch")
                return false
            }
            do {
                try fullReport.save(to: reportURL)
                print("VERIFY FAIL: report overwrote existing destination")
                return false
            } catch { }
            do {
                try fullReport.save(to: healthSource.appendingPathComponent("must-not-write.txt"))
                print("VERIFY FAIL: report wrote inside source")
                return false
            } catch { }
            let sourceLink = destination.appendingPathComponent("source-link")
            try FileManager.default.createSymbolicLink(at: sourceLink, withDestinationURL: healthSource)
            do {
                try fullReport.save(to: sourceLink.appendingPathComponent("must-not-write.txt"))
                print("VERIFY FAIL: report wrote through source symlink")
                return false
            } catch { }
            var outsideFile = fullReport.issues[0].files[0]
            outsideFile.sourceURL = reportURL
            guard fullReport.revealableURL(for: outsideFile) == nil,
                  !FileManager.default.fileExists(atPath: healthSource.appendingPathComponent("must-not-write.txt").path) else {
                print("VERIFY FAIL: source containment guard failed")
                return false
            }
            print("VERIFY PASS: card health full evidence (8 issues, 14 file entries), exact unmatched groups, report round-trip, no-overwrite and source/symlink protection")

            var intermittentOptionalChannelClips: [ClipItem] = []
            for index in 0..<10 {
                let timestamp = baseTimestamp.addingTimeInterval(Double(index * 60))
                for channel in (index < 2 ? ["front", "interior"] : ["front"]) {
                    var clip = ClipItem(
                        sourceURL: healthSource.appendingPathComponent("optional-\(index)-\(channel).mp4"),
                        relativePath: "health/optional-\(index)-\(channel).mp4",
                        filename: "optional-\(index)-\(channel).mp4",
                        mode: "parking_motion",
                        channel: channel,
                        timestamp: timestamp,
                        size: 2_048,
                        extensionLowercased: "mp4",
                        excludedReason: nil
                    )
                    clip.timestampSource = .filename
                    intermittentOptionalChannelClips.append(clip)
                }
            }
            guard CardHealthAnalyzer().missingChannelIssues(in: intermittentOptionalChannelClips).isEmpty else {
                print("VERIFY FAIL: a briefly present optional channel was treated as card-wide")
                return false
            }

            try Data("model=E1PRO".utf8).write(to: source.appendingPathComponent("GPS/E1PRO_Settings.ini"))
            try Data(repeating: 1, count: 2048).write(to: source.appendingPathComponent("Normal/20260101_120000_00001_N_A.MP4"))
            try Data(repeating: 2, count: 1024).write(to: source.appendingPathComponent("Parking/20260101_121000_00002_P_A.MP4"))
            try FileManager.default.createDirectory(at: source.appendingPathComponent("Config", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: source.appendingPathComponent("SETTING", isDirectory: true), withIntermediateDirectories: true)
            try Data("resolution=4k".utf8).write(to: source.appendingPathComponent("Config/settings.ini"))
            try Data("private bluetooth id".utf8).write(to: source.appendingPathComponent("Config/bt_ssid.bin"))
            try Data("password=secret".utf8).write(to: source.appendingPathComponent("Config/wifi_password.ini"))
            try Data("unique-device-id".utf8).write(to: source.appendingPathComponent("SETTING/device.uid"))
            try Data("not a settings file".utf8).write(to: source.appendingPathComponent("Config/helper.exe"))

            let backupSource = temp.appendingPathComponent("Time Machine Backups", isDirectory: true)
            let emptySource = temp.appendingPathComponent("Generic Storage", isDirectory: true)
            try FileManager.default.createDirectory(at: backupSource.appendingPathComponent("Backups.backupdb", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: emptySource, withIntermediateDirectories: true)

            let scanner = CardScanner()
            guard let t330WProfile = profiles.first(where: { $0.id == "viofo-t330w" }),
                  t330WProfile.osdSpec?.matchStrings == ["VIOFO T330W"],
                  KnownDashcamCatalog.models.contains(where: { $0.manufacturer == "VIOFO" && $0.model == "T330W" }) else {
                print("VERIFY FAIL: T330W exact-stamp profile or catalog identity missing")
                return false
            }
            let t330WSource = temp.appendingPathComponent("Unlabeled-T330W-fixture", isDirectory: true)
            for folder in ["DCIM/Movie", "DCIM/Movie/Parking", "DCIM/Movie/RO", "DCIM/Photo"] {
                try FileManager.default.createDirectory(at: t330WSource.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            let t330WNames = ["2026_1010_152138_000028F.MP4", "2026_1010_152138_000029I.MP4", "2026_1010_152138_000030R.MP4"]
            for name in t330WNames {
                try Data([1]).write(to: t330WSource.appendingPathComponent("DCIM/Movie/\(name)"))
            }
            for name in ["2026_1010_155138_000031PF.MP4", "2026_1010_155138_000032PI.MP4", "2026_1010_155138_000033PR.MP4"] {
                try Data([1]).write(to: t330WSource.appendingPathComponent("DCIM/Movie/RO/\(name)"))
            }
            let t330WithoutStamp = try scanner.scan(sourceURL: t330WSource, profiles: profiles)
            guard t330WithoutStamp.selectedProfile?.id == DashcamProfile.genericNewDashcam.id,
                  !t330WithoutStamp.clips.contains(where: { $0.channel == "unknown" }) else {
                print("VERIFY FAIL: T330W shared VIOFO layout was falsely exact-identified or lost channels")
                return false
            }
            if let ownerFrameVideo = ProcessInfo.processInfo.environment["DASHCAM_T330W_VIDEO_FIXTURE"] {
                let fixtureURL = URL(fileURLWithPath: ownerFrameVideo)
                let frontURL = t330WSource.appendingPathComponent("DCIM/Movie/\(t330WNames[0])")
                try FileManager.default.removeItem(at: frontURL)
                try FileManager.default.copyItem(at: fixtureURL, to: frontURL)
                let t330WithStamp = try scanner.scanWithOSD(sourceURL: t330WSource, profiles: profiles)
                guard t330WithStamp.selectedProfile?.id == t330WProfile.id,
                      t330WithStamp.clips.contains(where: { $0.channel == "front" }),
                      t330WithStamp.clips.filter({ $0.relativePath.contains("/RO/") }).allSatisfy({ $0.mode != "parking_impact_detection" }),
                      t330WithStamp.diagnostics.contains(where: { $0.stage == "osd_ocr_probe" && $0.profileID == t330WProfile.id && $0.outcome == "matched" }) else {
                    print("VERIFY FAIL: T330W stamp OCR, channels or neutral RO parking classification")
                    return false
                }
                if let noStampVideo = ProcessInfo.processInfo.environment["DASHCAM_T330W_NO_STAMP_VIDEO_FIXTURE"] {
                    try FileManager.default.removeItem(at: frontURL)
                    try FileManager.default.copyItem(at: URL(fileURLWithPath: noStampVideo), to: frontURL)
                    let noStampScan = try scanner.scanWithOSD(sourceURL: t330WSource, profiles: profiles)
                    guard noStampScan.selectedProfile?.id == DashcamProfile.genericNewDashcam.id,
                          !noStampScan.diagnostics.contains(where: { $0.stage == "osd_ocr_probe" && $0.profileID == t330WProfile.id && $0.outcome == "matched" }) else {
                        print("VERIFY FAIL: card without a model stamp falsely matched T330W")
                        return false
                    }
                }
            }
            guard let arc700Profile = profiles.first(where: { $0.id == "thinkware-arc-700" }),
                  let arc900Profile = profiles.first(where: { $0.id == "thinkware-arc-900" }) else {
                print("VERIFY FAIL: ARC 700/900 manual-backed seed profiles did not load")
                return false
            }
            let arc700Source = temp.appendingPathComponent("Thinkware ARC 700", isDirectory: true)
            for folder in ["cont_rec", "evt_rec", "manual_rec", "motion_timelapse_rec", "parking_rec"] {
                try FileManager.default.createDirectory(at: arc700Source.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
            }
            let arc700Files = [
                arc700Source.appendingPathComponent("cont_rec/REC_20260812_223300_F.MP4"),
                arc700Source.appendingPathComponent("evt_rec/EVT_20260812_223400_R.MP4"),
                arc700Source.appendingPathComponent("manual_rec/MAN_20260812_223500_F.MP4"),
                arc700Source.appendingPathComponent("motion_timelapse_rec/MOT_20260812_223600_R.MP4"),
                arc700Source.appendingPathComponent("parking_rec/PAK_20260812_223700_F.MP4")
            ]
            for (index, fileURL) in arc700Files.enumerated() {
                try Data(repeating: UInt8(91 + index), count: 1024).write(to: fileURL)
            }
            let arc700Clips = scanner.classify(files: arc700Files, sourceURL: arc700Source, profile: arc700Profile)
            guard Set(arc700Clips.map(\.channel)) == ["front", "rear"],
                  arc700Clips.first(where: { $0.filename.hasPrefix("EVT_") })?.mode == "driving_event",
                  arc700Clips.first(where: { $0.filename.hasPrefix("MAN_") })?.mode == "manual",
                  arc700Clips.first(where: { $0.filename.hasPrefix("MOT_") })?.isParkingFootage == true,
                  arc700Clips.first(where: { $0.filename.hasPrefix("PAK_") })?.isParkingFootage == true else {
                print("VERIFY FAIL: ARC 700 manual layout did not classify F/R and recording folders: \(arc700Clips.map { "\($0.filename):\($0.mode):\($0.channel)" }.sorted())")
                return false
            }
            let arc900Source = temp.appendingPathComponent("Thinkware ARC 900", isDirectory: true)
            for folder in ["cont_rec", "evt_rec", "motion_rec", "parking_rec", "manual_rec", "sos_rec"] {
                try FileManager.default.createDirectory(at: arc900Source.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
            }
            let arc900Files = [
                arc900Source.appendingPathComponent("cont_rec/REC_20260812_223300_F.MP4"),
                arc900Source.appendingPathComponent("motion_rec/MOT_20260812_223600_R.MP4"),
                arc900Source.appendingPathComponent("sos_rec/SOS_20260812_223700_F.MP4")
            ]
            for (index, fileURL) in arc900Files.enumerated() {
                try Data(repeating: UInt8(96 + index), count: 1024).write(to: fileURL)
            }
            let arc900Clips = scanner.classify(files: arc900Files, sourceURL: arc900Source, profile: arc900Profile)
            guard Set(arc900Clips.map(\.channel)) == ["front", "rear"],
                  arc900Clips.first(where: { $0.filename.hasPrefix("MOT_") })?.isParkingFootage == true,
                  arc900Clips.first(where: { $0.filename.hasPrefix("SOS_") })?.mode == "sos" else {
                print("VERIFY FAIL: ARC 900 manual layout did not classify F/R and recording folders: \(arc900Clips.map { "\($0.filename):\($0.mode):\($0.channel)" }.sorted())")
                return false
            }
            let arc800Source = temp.appendingPathComponent("Thinkware ARC 800", isDirectory: true)
            for folder in [".SETTING", "cont_rec", "evt_rec", "motion_timelapse_rec", "parking_rec", "manual_rec", "Safety_Box", "sos_rec"] {
                try FileManager.default.createDirectory(
                    at: arc800Source.appendingPathComponent(folder, isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            try "{\"model\": \"ARC800\", \"fwver\": \"v1.01.00\"}".data(using: .utf8)?.write(
                to: arc800Source.appendingPathComponent(".SETTING/dashcam.inf")
            )
            try Data(repeating: 85, count: 1024).write(to: arc800Source.appendingPathComponent("cont_rec/REC_20260812_223300_F.MP4"))
            try Data(repeating: 86, count: 1024).write(to: arc800Source.appendingPathComponent("cont_rec/REC_20260812_223300_R.MP4"))
            try Data(repeating: 87, count: 1024).write(to: arc800Source.appendingPathComponent("evt_rec/EVT_20260812_223400_F.MP4"))
            try Data(repeating: 88, count: 1024).write(to: arc800Source.appendingPathComponent("motion_timelapse_rec/MOT_20260812_223500_R.MP4"))
            try Data(repeating: 89, count: 1024).write(to: arc800Source.appendingPathComponent("parking_rec/PAK_20260812_223600_F.MP4"))
            try Data(repeating: 90, count: 1024).write(to: arc800Source.appendingPathComponent("manual_rec/MAN_20260812_223700_R.MP4"))
            try Data(repeating: 91, count: 1024).write(to: arc800Source.appendingPathComponent("Safety_Box/SAVED_20260812_223800_F.MP4"))
            let arc800Scan = try scanner.scan(sourceURL: arc800Source, profiles: profiles)
            guard arc800Scan.selectedProfile?.id == "thinkware-arc-800",
                  arc800Scan.identifiedCamera?.model == "ARC 800",
                  arc800Scan.clips.first(where: { $0.filename.hasPrefix("REC_") && $0.filename.hasSuffix("_F.MP4") })?.channel == "front",
                  arc800Scan.clips.first(where: { $0.filename.hasPrefix("REC_") && $0.filename.hasSuffix("_R.MP4") })?.channel == "rear",
                  arc800Scan.clips.first(where: { $0.filename.hasPrefix("EVT_") })?.mode == "driving_event",
                  arc800Scan.clips.first(where: { $0.filename.hasPrefix("MOT_") })?.isParkingFootage == true,
                  arc800Scan.clips.first(where: { $0.filename.hasPrefix("PAK_") })?.mode == "parking_impact_detection",
                  arc800Scan.clips.first(where: { $0.filename.hasPrefix("MAN_") })?.mode == "manual",
                  arc800Scan.clips.first(where: { $0.filename.hasPrefix("SAVED_") })?.mode == "saved" else {
                print("VERIFY FAIL: ARC 800 card scan did not select the exact profile and classify front/rear recording modes: profile=\(arc800Scan.selectedProfile?.id ?? "nil"), identified=\(String(describing: arc800Scan.identifiedCamera)), clips=\(arc800Scan.clips.map { "\($0.filename):\($0.mode):\($0.channel)" }.sorted())")
                return false
            }
            let arc800TimelapseMoments: [(key: Int, timestamp: Date, totalBytes: Int64)] = (0..<4).map { offset in
                (key: offset, timestamp: Date(timeIntervalSince1970: TimeInterval(offset * 60)), totalBytes: 5_000_000)
            }
            let arc800Patterns = scanner.inferParkingPatternsByMoment(
                arc800TimelapseMoments,
                defaultPattern: .motionDetection,
                profileID: "thinkware-arc-800"
            )
            guard Set(arc800Patterns.values) == [.timelapse] else {
                print("VERIFY FAIL: ARC 800 compact recurring parking clips must be timelapse, not continuous low bitrate: \(arc800Patterns)")
                return false
            }
            let ottoSafeSource = temp.appendingPathComponent("OttoSafe", isDirectory: true)
            for folder in ["norm", "back_norm", "emr", "back_emr", "Photo"] {
                try FileManager.default.createDirectory(
                    at: ottoSafeSource.appendingPathComponent(folder, isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            try Data(repeating: 81, count: 1024).write(to: ottoSafeSource.appendingPathComponent("norm/2026_08_12_064857_01.TS"))
            try Data(repeating: 82, count: 1024).write(to: ottoSafeSource.appendingPathComponent("back_norm/2026_08_12_064857_01_b.TS"))
            try Data(repeating: 83, count: 1024).write(to: ottoSafeSource.appendingPathComponent("emr/2026_08_12_064900_02.TS"))
            try Data(repeating: 84, count: 1024).write(to: ottoSafeSource.appendingPathComponent("back_emr/2026_08_12_064900_02_b.TS"))
            let ottoSafeScan = try scanner.scan(sourceURL: ottoSafeSource, profiles: profiles)
            guard ottoSafeScan.selectedProfile?.id == "ottocast-ottosafe-cam",
                  ottoSafeScan.clips.first(where: { $0.relativePath.hasPrefix("norm/") })?.channel == "front",
                  ottoSafeScan.clips.first(where: { $0.relativePath.hasPrefix("emr/") })?.channel == "front",
                  ottoSafeScan.clips.first(where: { $0.relativePath.hasPrefix("back_norm/") })?.channel == "rear",
                  ottoSafeScan.clips.first(where: { $0.relativePath.hasPrefix("back_emr/") })?.channel == "rear" else {
                let observedChannels = ottoSafeScan.clips.map { "\($0.relativePath):\($0.channel)" }.sorted()
                print("VERIFY FAIL: OttoSafe non-_b clips should be Front and _b clips should be Rear: profile=\(ottoSafeScan.selectedProfile?.id ?? "nil"), channels=\(observedChannels)")
                return false
            }
            let blackVueCardSource = scanner.mountedSource(
                forUserSelectedURL: URL(fileURLWithPath: "/Volumes/BLACKVUE/BlackVue/Record", isDirectory: true)
            )
            guard blackVueCardSource.url.path == "/Volumes/BLACKVUE/BlackVue/Record",
                  blackVueCardSource.name == "Record" else {
                print("VERIFY FAIL: nested volume selection did not keep its exact source path: \(blackVueCardSource.url.path)")
                return false
            }
            let manualFolderSource = scanner.mountedSource(forUserSelectedURL: source)
            guard manualFolderSource.url == source.standardizedFileURL else {
                print("VERIFY FAIL: non-volume manual folder should keep exact source path")
                return false
            }
            guard scanner.shouldShowMountedSource(source, showAllVolumes: false) else {
                print("VERIFY FAIL: dashcam-like source was filtered")
                return false
            }
            guard !scanner.shouldShowMountedSource(backupSource, showAllVolumes: false) else {
                print("VERIFY FAIL: backup source was not filtered")
                return false
            }
            guard !scanner.shouldShowMountedSource(emptySource, showAllVolumes: false) else {
                print("VERIFY FAIL: empty storage source was not filtered")
                return false
            }
            guard scanner.shouldShowMountedSource(backupSource, showAllVolumes: true) else {
                print("VERIFY FAIL: show all did not reveal backup source")
                return false
            }
            let emptyScan = try scanner.scan(sourceURL: emptySource, profiles: profiles)
            guard emptyScan.selectedProfile == nil, emptyScan.candidates.isEmpty else {
                print("VERIFY FAIL: empty source selected a profile")
                return false
            }

            let unsupportedKnownSource = temp.appendingPathComponent("E360 ACE", isDirectory: true)
            try FileManager.default.createDirectory(at: unsupportedKnownSource.appendingPathComponent("Normal", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 31, count: 1024).write(to: unsupportedKnownSource.appendingPathComponent("Normal/20260610_101112_00001_N_A.MP4"))
            let unsupportedKnownScan = try scanner.scan(sourceURL: unsupportedKnownSource, profiles: [])
            guard unsupportedKnownScan.selectedProfile?.id == "generic-new-dashcam",
                  unsupportedKnownScan.identifiedCamera == nil,
                  KnownDashcamCatalog.exactVolumeLabelMatch(unsupportedKnownSource.lastPathComponent)?.model == "E360 ACE" else {
                print("VERIFY FAIL: internal catalog label should stay a private hint, not a detected camera")
                return false
            }

            let unknownSource = temp.appendingPathComponent("unsupported-card", isDirectory: true)
            try FileManager.default.createDirectory(at: unknownSource.appendingPathComponent("Driving", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: unknownSource.appendingPathComponent("Parking/Event", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: unknownSource.appendingPathComponent("Events", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: unknownSource.appendingPathComponent("Photo", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 10, count: 1024).write(to: unknownSource.appendingPathComponent("Driving/20260608_101112_F.MP4"))
            try Data(repeating: 11, count: 1024).write(to: unknownSource.appendingPathComponent("Driving/20260608_101112_R.MP4"))
            try Data(repeating: 12, count: 1024).write(to: unknownSource.appendingPathComponent("Parking/Event/20260608_111213_PR.MP4"))
            try Data(repeating: 13, count: 1024).write(to: unknownSource.appendingPathComponent("Events/REC_20260608_121314_SOS.MOV"))
            let roughDateVideo = unknownSource.appendingPathComponent("Driving/NO_DATE_FRONT.AVI")
            try Data(repeating: 14, count: 1024).write(to: roughDateVideo)
            if let roughDate = ISO8601DateFormatter().date(from: "2026-06-07T09:30:00Z") {
                try FileManager.default.setAttributes([.modificationDate: roughDate], ofItemAtPath: roughDateVideo.path)
            }
            try Data(repeating: 15, count: 1024).write(to: unknownSource.appendingPathComponent("Photo/IMG_0001.PNG"))
            try Data(repeating: 16, count: 1024).write(to: unknownSource.appendingPathComponent("Parking/20120101_010101_F.TS"))

            let unknownScan = try scanner.scan(sourceURL: unknownSource, profiles: profiles)
            guard unknownScan.selectedProfile?.id == "generic-new-dashcam" else {
                print("VERIFY FAIL: unsupported card did not use generic fallback: \(unknownScan.selectedProfile?.id ?? "nil")")
                return false
            }
            guard unknownScan.clips.count == 7, unknownScan.clips.allSatisfy({ $0.timestamp != nil }) else {
                print("VERIFY FAIL: unsupported card did not parse generic timestamps")
                return false
            }
            guard Set(unknownScan.clips.map(\.channel)) == ["front", "rear", "unknown"] else {
                print("VERIFY FAIL: unsupported card channels wrong: \(Set(unknownScan.clips.map(\.channel)).sorted())")
                return false
            }
            guard unknownScan.clips.contains(where: { $0.filename == "NO_DATE_FRONT.AVI" && $0.timestampSource == .filesystemModified }) else {
                print("VERIFY FAIL: unsupported AVI did not fall back to file modified date")
                return false
            }
            guard unknownScan.clips.contains(where: { $0.filename == "20120101_010101_F.TS" && $0.hasSuspiciousTimestamp }) else {
                print("VERIFY FAIL: suspicious unset-clock timestamp was not flagged")
                return false
            }
            guard unknownScan.clips.contains(where: { $0.filename == "IMG_0001.PNG" && $0.isPhoto }) else {
                print("VERIFY FAIL: unsupported PNG photo was not treated as a photo")
                return false
            }
            let unknownCategories = Dictionary(
                grouping: unknownScan.clips.filter { $0.excludedReason == nil },
                by: \.outputCategory
            )
            .mapValues(\.count)
            guard unknownCategories["Driving"] == 3,
                  unknownCategories["Parking"] == 1,
                  unknownCategories["Parking Events"] == 1,
                  unknownCategories["Protected"] == 1,
                  unknownCategories["Photos"] == 1 else {
                print("VERIFY FAIL: unsupported card categories wrong: \(unknownCategories)")
                return false
            }
            guard unknownScan.diagnostics.contains(where: { $0.stage == "generic_fallback" }) else {
                print("VERIFY FAIL: unsupported card generic diagnostic missing")
                return false
            }

            let sonySource = temp.appendingPathComponent("A7III 128", isDirectory: true)
            try FileManager.default.createDirectory(at: sonySource.appendingPathComponent("PRIVATE/M4ROOT/CLIP", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: sonySource.appendingPathComponent("PRIVATE/M4ROOT/THMBNL", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: sonySource.appendingPathComponent("DCIM/100MSDCF", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 51, count: 2048).write(to: sonySource.appendingPathComponent("PRIVATE/M4ROOT/CLIP/C0001.MP4"))
            try Data(repeating: 52, count: 1024).write(to: sonySource.appendingPathComponent("PRIVATE/M4ROOT/THMBNL/C0001T01.JPG"))
            let sonyRaw = sonySource.appendingPathComponent("DCIM/100MSDCF/A7307789.ARW")
            let sonyJPEG = sonySource.appendingPathComponent("DCIM/100MSDCF/A7307790.JPG")
            try Data(repeating: 53, count: 4096).write(to: sonyRaw)
            try Data(repeating: 54, count: 3072).write(to: sonyJPEG)
            let today = Date()
            try FileManager.default.setAttributes([.modificationDate: today], ofItemAtPath: sonyRaw.path)
            try FileManager.default.setAttributes([.modificationDate: today], ofItemAtPath: sonyJPEG.path)
            let sonyScan = try scanner.scan(sourceURL: sonySource, profiles: profiles)
            guard sonyScan.selectedProfile?.id == "sony-a7-iii" else {
                print("VERIFY FAIL: Sony A7 III card was not selected: \(sonyScan.selectedProfile?.id ?? "nil")")
                return false
            }
            guard let sonyRawClip = sonyScan.clips.first(where: { $0.filename == "A7307789.ARW" }),
                  sonyRawClip.isPhoto,
                  sonyRawClip.mode == "raw",
                  sonyRawClip.displayMode == "RAW",
                  sonyRawClip.outputCategory == "Photos",
                  sonyRawClip.timestampSource == .filesystemModified else {
                print("VERIFY FAIL: Sony ARW was not classified as a RAW photo")
                return false
            }
            guard let sonyVideoClip = sonyScan.clips.first(where: { $0.filename == "C0001.MP4" }),
                  sonyVideoClip.isVideo,
                  sonyVideoClip.mode == "video",
                  sonyVideoClip.displayMode == "Video",
                  sonyVideoClip.outputCategory == "Video" else {
                print("VERIFY FAIL: Sony video should display as Video, got \(sonyScan.clips.first(where: { $0.filename == "C0001.MP4" })?.displayMode ?? "nil")")
                return false
            }
            guard let sonyJPEGClip = sonyScan.clips.first(where: { $0.filename == "A7307790.JPG" }),
                  sonyJPEGClip.isPhoto,
                  sonyJPEGClip.mode == "jpeg",
                  sonyJPEGClip.displayMode == "JPEG",
                  sonyJPEGClip.outputCategory == "Photos" else {
                print("VERIFY FAIL: Sony full-size JPEG was not classified as a JPEG photo")
                return false
            }
            guard sonyScan.clips.first(where: { $0.filename == "C0001T01.JPG" })?.excludedReason != nil else {
                print("VERIFY FAIL: Sony clip thumbnail should be excluded from downloads")
                return false
            }
            guard sonyScan.clips.filter({ $0.excludedReason == nil }).map(\.filename).sorted() == ["A7307789.ARW", "A7307790.JPG", "C0001.MP4"] else {
                print("VERIFY FAIL: Sony downloadable items should include real media only: \(sonyScan.clips.filter({ $0.excludedReason == nil }).map(\.filename).sorted())")
                return false
            }
            var sonyFilters = FilterState()
            sonyFilters.selectedModes = Set(sonyScan.clips.filter(\.isVideo).map(\.mode))
            sonyFilters.selectedChannels = Set(sonyScan.clips.filter(\.isVideo).map(\.channel))
            sonyFilters.includePhotos = true
            sonyFilters.useStartDate = true
            sonyFilters.useEndDate = true
            sonyFilters.startDate = today
            sonyFilters.endDate = today
            let sonyPlan = CopyPlanner().makePlan(
                sourceRoot: sonySource,
                destinationRoot: destination,
                profile: sonyScan.selectedProfile ?? .genericNewDashcam,
                clips: sonyScan.clips,
                filters: sonyFilters
            )
            guard sonyPlan.items.contains(where: { $0.displayFilename == "A7307789.ARW" }),
                  sonyPlan.items.contains(where: { $0.displayFilename == "A7307790.JPG" }),
                  !sonyPlan.items.contains(where: { $0.displayFilename == "C0001T01.JPG" }) else {
                print("VERIFY FAIL: Sony Today filter plan should include full images but not thumbnails: \(sonyPlan.items.map(\.displayFilename).sorted())")
                return false
            }
            let sonyPlanFilenames = sonyPlan.items.map(\.displayFilename)
            guard let videoIndex = sonyPlanFilenames.firstIndex(of: "C0001.MP4"),
                  let rawIndex = sonyPlanFilenames.firstIndex(of: "A7307789.ARW"),
                  let jpegIndex = sonyPlanFilenames.firstIndex(of: "A7307790.JPG"),
                  videoIndex < rawIndex,
                  videoIndex < jpegIndex else {
                print("VERIFY FAIL: Sony review plan should group videos before photos by default: \(sonyPlanFilenames)")
                return false
            }
            let sonyCameraUI = MainActor.assumeIsolated { () -> (showChannelFilter: Bool, includePhotos: Bool) in
                let viewModel = TransferViewModel()
                viewModel.selectedProfile = sonyScan.selectedProfile
                viewModel.clips = sonyScan.clips
                viewModel.resetFiltersForCurrentClips()
                return (viewModel.shouldShowChannelFilter, viewModel.filters.includePhotos)
            }
            guard !sonyCameraUI.showChannelFilter, sonyCameraUI.includePhotos else {
                print("VERIFY FAIL: single-lens Sony camera should hide channel controls and include photos by default")
                return false
            }

            let unknownVantrueSource = temp.appendingPathComponent("unknown-vantrue-family", isDirectory: true)
            try FileManager.default.createDirectory(at: unknownVantrueSource.appendingPathComponent("Normal", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: unknownVantrueSource.appendingPathComponent("Parking", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 21, count: 1024).write(to: unknownVantrueSource.appendingPathComponent("Normal/20260610_101112_00001_N_A.MP4"))
            try Data(repeating: 22, count: 1024).write(to: unknownVantrueSource.appendingPathComponent("Normal/20260610_101112_00001_N_B.MP4"))
            try Data(repeating: 23, count: 1024).write(to: unknownVantrueSource.appendingPathComponent("Normal/20260610_101112_00001_N_C.MP4"))
            try Data(repeating: 24, count: 1024).write(to: unknownVantrueSource.appendingPathComponent("Parking/20260610_111213_00002_P_A.MP4"))
            let unknownVantrueScan = try scanner.scan(sourceURL: unknownVantrueSource, profiles: profiles)
            guard unknownVantrueScan.selectedProfile?.id == "generic-new-dashcam" else {
                print("VERIFY FAIL: unknown Vantrue-style card should stay generic, got \(unknownVantrueScan.selectedProfile?.id ?? "nil")")
                return false
            }
            guard Set(unknownVantrueScan.clips.map(\.channel)) == ["channel_a", "channel_b", "channel_c"] else {
                print("VERIFY FAIL: unknown Vantrue-style channels wrong: \(Set(unknownVantrueScan.clips.map(\.channel)).sorted())")
                return false
            }
            guard Set(unknownVantrueScan.clips.map(\.displayChannel)) == ["Channel A", "Channel B", "Channel C"] else {
                print("VERIFY FAIL: unknown Vantrue-style channel labels wrong: \(Set(unknownVantrueScan.clips.map(\.displayChannel)).sorted())")
                return false
            }

            let n4ProSSource = temp.appendingPathComponent("N4 Pro S", isDirectory: true)
            try FileManager.default.createDirectory(at: n4ProSSource.appendingPathComponent("Normal", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: n4ProSSource.appendingPathComponent("Event", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: n4ProSSource.appendingPathComponent("Parking", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 31, count: 1024).write(to: n4ProSSource.appendingPathComponent("Normal/20260610_101112_00001_N_A.MP4"))
            try Data(repeating: 32, count: 1024).write(to: n4ProSSource.appendingPathComponent("Normal/20260610_101112_00001_N_B.MP4"))
            try Data(repeating: 33, count: 1024).write(to: n4ProSSource.appendingPathComponent("Normal/20260610_101112_00001_N_C.MP4"))
            let n4ProSClips = scanner.classifyWithParkingPatterns(
                files: [
                    n4ProSSource.appendingPathComponent("Normal/20260610_101112_00001_N_A.MP4"),
                    n4ProSSource.appendingPathComponent("Normal/20260610_101112_00001_N_B.MP4"),
                    n4ProSSource.appendingPathComponent("Normal/20260610_101112_00001_N_C.MP4")
                ],
                sourceURL: n4ProSSource,
                profile: n4ProSProfile
            ).clips
            let n4ProSDisplayChannels = Set(n4ProSClips.map { $0.displayChannel })
            guard n4ProSDisplayChannels == ["Front", "Interior", "Rear"] else {
                print("VERIFY FAIL: N4 Pro S channel labels wrong: \(n4ProSDisplayChannels.sorted())")
                return false
            }

            let botslabSource = temp.appendingPathComponent("NO NAME", isDirectory: true)
            for folder in [
                "MISC",
                "360CARDVR/REC/FRONT",
                "360CARDVR/REC/REAR",
                "360CARDVR/REC/LEFT",
                "360CARDVR/REC/RIGHT",
                "360CARDVR/PARKING/FRONT",
                "360CARDVR/PARKING/REAR",
                "360CARDVR/PARKING/LEFT",
                "360CARDVR/PARKING/RIGHT",
                "360CARDVR/SECVIDEO/FRONT",
                "360CARDVR/SECVIDEO/REAR",
                "360CARDVR/SECVIDEO/LEFT"
            ] {
                try FileManager.default.createDirectory(at: botslabSource.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
            }
            try Data().write(to: botslabSource.appendingPathComponent("MISC/G980HMCN5291.TXT"))
            let botslabSamples: [(String, String)] = [
                ("360CARDVR/REC/FRONT", "AA"),
                ("360CARDVR/REC/REAR", "AB"),
                ("360CARDVR/REC/LEFT", "AC"),
                ("360CARDVR/REC/RIGHT", "AD"),
                ("360CARDVR/PARKING/FRONT", "AA"),
                ("360CARDVR/PARKING/REAR", "AB"),
                ("360CARDVR/PARKING/LEFT", "AC"),
                ("360CARDVR/PARKING/RIGHT", "AD"),
                ("360CARDVR/SECVIDEO/FRONT", "AA"),
                ("360CARDVR/SECVIDEO/REAR", "AB"),
                ("360CARDVR/SECVIDEO/LEFT", "AC")
            ]
            for (folder, suffix) in botslabSamples {
                try Data(repeating: 31, count: 2048).write(
                    to: botslabSource.appendingPathComponent("\(folder)/20260609135005_000001\(suffix).MP4")
                )
            }
            guard scanner.shouldShowMountedSource(botslabSource, showAllVolumes: false) else {
                print("VERIFY FAIL: Botslab-style 360CARDVR card was filtered from sources")
                return false
            }
            let botslabScan = try scanner.scan(sourceURL: botslabSource, profiles: profiles)
            guard botslabScan.selectedProfile?.id == "botslab-g980h" else {
                print("VERIFY FAIL: Botslab G980H fixture selected \(botslabScan.selectedProfile?.id ?? "nil")")
                return false
            }
            guard Set(botslabScan.clips.map(\.channel)) == ["front", "rear", "left", "right"] else {
                print("VERIFY FAIL: Botslab channels wrong: \(Set(botslabScan.clips.map(\.channel)).sorted())")
                return false
            }
            guard botslabScan.clips.contains(where: { $0.channel == "left" && $0.outputCategory == "Driving" }),
                  botslabScan.clips.contains(where: { $0.channel == "right" && $0.isParkingFootage }) else {
                print("VERIFY FAIL: Botslab mode/channel classification wrong")
                return false
            }
            guard botslabScan.clips.contains(where: { $0.relativePath.hasPrefix("360CARDVR/SECVIDEO/") && $0.displayMode == "Parking Timelapse" }) else {
                print("VERIFY FAIL: Botslab SECVIDEO clips should be Parking Timelapse")
                return false
            }

            let unknown360Source = temp.appendingPathComponent("unknown-360cardvr", isDirectory: true)
            try FileManager.default.createDirectory(at: unknown360Source.appendingPathComponent("360CARDVR/REC/FRONT", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: unknown360Source.appendingPathComponent("360CARDVR/REC/LEFT", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 32, count: 2048).write(to: unknown360Source.appendingPathComponent("360CARDVR/REC/FRONT/20260609135005_000001AA.MP4"))
            try Data(repeating: 33, count: 2048).write(to: unknown360Source.appendingPathComponent("360CARDVR/REC/LEFT/20260609135005_000002AC.MP4"))
            guard scanner.shouldShowMountedSource(unknown360Source, showAllVolumes: false) else {
                print("VERIFY FAIL: unknown 360CARDVR card was filtered from sources")
                return false
            }
            let unknown360Scan = try scanner.scan(sourceURL: unknown360Source, profiles: profiles)
            guard unknown360Scan.selectedProfile?.id == "generic-new-dashcam" else {
                print("VERIFY FAIL: unknown 360CARDVR card should stay generic, got \(unknown360Scan.selectedProfile?.id ?? "nil")")
                return false
            }
            guard Set(unknown360Scan.clips.map(\.channel)) == ["front", "left"] else {
                print("VERIFY FAIL: unknown 360CARDVR generic channels wrong: \(Set(unknown360Scan.clips.map(\.channel)).sorted())")
                return false
            }

            let goProSource = temp.appendingPathComponent("HERO9 Black", isDirectory: true)
            try FileManager.default.createDirectory(at: goProSource.appendingPathComponent("DCIM/100GOPRO", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: goProSource.appendingPathComponent("DCIM/101GOPRO", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: goProSource.appendingPathComponent("MISC", isDirectory: true), withIntermediateDirectories: true)
            try Data("""
            {
            "info version":"2.0",
            "firmware version":"HD9.01.01.72.00",
            "wifi mac":"001122334455",
            "camera type":"HERO9 Black",
            "camera serial number":"C0000000000000",
            }
            """.utf8).write(to: goProSource.appendingPathComponent("MISC/version.txt"))
            try Data(repeating: 41, count: 2048).write(to: goProSource.appendingPathComponent("DCIM/100GOPRO/GX010273.MP4"))
            try Data(repeating: 42, count: 2048).write(to: goProSource.appendingPathComponent("DCIM/100GOPRO/GX020273.MP4"))
            try Data(repeating: 45, count: 2048).write(to: goProSource.appendingPathComponent("DCIM/100GOPRO/GXAA0277.MP4"))
            for sequence in 9565...9570 {
                try Data(repeating: UInt8(50 + (sequence - 9565)), count: 2048).write(to: goProSource.appendingPathComponent("DCIM/100GOPRO/GXAD\(sequence).MP4"))
            }
            try Data(repeating: 43, count: 1024).write(to: goProSource.appendingPathComponent("DCIM/100GOPRO/GOPR0274.JPG"))
            try Data(repeating: 44, count: 1024).write(to: goProSource.appendingPathComponent("DCIM/100GOPRO/G0010275.JPG"))
            try Data("GoPro TimeWarp sample metadata".utf8).write(to: goProSource.appendingPathComponent("DCIM/100GOPRO/GX010276.MP4"))
            try Data(repeating: 46, count: 2048).write(to: goProSource.appendingPathComponent("DCIM/101GOPRO/GX010278.MP4"))
            guard scanner.shouldShowMountedSource(goProSource, showAllVolumes: false) else {
                print("VERIFY FAIL: GoPro HERO9 fixture was filtered from sources")
                return false
            }
            let goProScan = try scanner.scan(sourceURL: goProSource, profiles: profiles)
            guard goProScan.selectedProfile?.id == "gopro-hero9-black" else {
                print("VERIFY FAIL: GoPro HERO9 fixture selected \(goProScan.selectedProfile?.id ?? "nil")")
                return false
            }
            guard goProScan.candidates.first?.confidence == .high,
                  goProScan.candidates.first?.evidence.contains(where: { $0.contains("MISC/version.txt") }) == true else {
                print("VERIFY FAIL: GoPro HERO9 MISC/version.txt did not produce high-confidence model evidence")
                return false
            }
            guard goProScan.identifiedCamera?.model == "HERO9 Black",
                  goProScan.identifiedCamera?.isSupported == true,
                  goProScan.identifiedCamera?.evidence.contains(where: { $0.lowercased().contains("serial") || $0.lowercased().contains("wifi") }) == false else {
                print("VERIFY FAIL: GoPro HERO9 safe version.txt identification wrong: \(String(describing: goProScan.identifiedCamera))")
                return false
            }
            guard goProScan.clips.count == 13,
                  Set(goProScan.clips.map(\.channel)) == ["primary"],
                  goProScan.clips.filter(\.isVideo).count == 11,
                  goProScan.clips.filter(\.isPhoto).count == 2 else {
                print("VERIFY FAIL: GoPro media classification wrong: clips=\(goProScan.clips.count), channels=\(Set(goProScan.clips.map(\.channel)).sorted())")
                return false
            }
            guard goProScan.clips.contains(where: { $0.relativePath == "DCIM/101GOPRO/GX010278.MP4" && $0.mode == "regular_recording" }) else {
                print("VERIFY FAIL: GoPro overflow folder DCIM/101GOPRO was not imported")
                return false
            }
            guard goProScan.clips.contains(where: { $0.filename == "GXAA0277.MP4" && $0.mode == "regular_recording" && $0.outputCategory == "Regular Recording" }) else {
                print("VERIFY FAIL: GoPro letter-token MP4 was not classified as regular recording")
                return false
            }
            guard goProScan.clips.filter({ $0.filename.hasPrefix("GXAD") && $0.mode == "looping" }).count == 6 else {
                print("VERIFY FAIL: GoPro same-prefix one-minute loop chunks were not classified as looping")
                return false
            }
            guard goProScan.clips.contains(where: { $0.filename == "GX010276.MP4" && $0.mode == "time_warp" && $0.outputCategory == "TimeWarp" }) else {
                print("VERIFY FAIL: GoPro TimeWarp hint was not classified separately")
                return false
            }
            let goProDefaultModes = Set(goProScan.clips.filter { $0.isVideo }.map(\.mode)).filter { mode in
                !["time_lapse", "timelapse_video", "time_warp", "timewarp", "time_lapse_or_timewarp"].contains(mode.lowercased())
            }
            var goProFilters = FilterState()
            goProFilters.selectedModes = goProDefaultModes
            goProFilters.selectedChannels = Set(goProScan.clips.filter { $0.isVideo }.map(\.channel))
            let goProPlan = CopyPlanner().makePlan(
                sourceRoot: goProSource,
                destinationRoot: temp.appendingPathComponent("GoPro Output", isDirectory: true),
                profile: goProScan.selectedProfile ?? .genericNewDashcam,
                clips: goProScan.clips,
                filters: goProFilters
            )
            guard goProPlan.items.map(\.clip.relativePath).sorted() == ["DCIM/100GOPRO/GX010273.MP4", "DCIM/100GOPRO/GX020273.MP4", "DCIM/100GOPRO/GXAA0277.MP4", "DCIM/100GOPRO/GXAD9565.MP4", "DCIM/101GOPRO/GX010278.MP4"],
                  goProPlan.items.contains(where: { $0.displayFilename == "GXAD9565-9570.MP4" && $0.sourceFileCount == 6 && $0.displaySource.contains("GXAD9565.MP4 ... GXAD9570.MP4") }) else {
                print("VERIFY FAIL: GoPro default-style plan should exclude photos and TimeWarp, got \(goProPlan.items.map(\.clip.filename).sorted())")
                return false
            }
            guard CopyPlanner().hasGoProLoopGroups(profile: goProScan.selectedProfile ?? .genericNewDashcam, clips: goProScan.clips),
                  !CopyPlanner().hasGoProLoopGroups(profile: .genericNewDashcam, clips: goProScan.clips) else {
                print("VERIFY FAIL: GoPro loop-group option visibility detection wrong")
                return false
            }

            var goProOriginalsFilters = goProFilters
            goProOriginalsFilters.goProLoopGroupOutput = .originalsOnly
            let goProOriginalsPlan = CopyPlanner().makePlan(
                sourceRoot: goProSource,
                destinationRoot: temp.appendingPathComponent("GoPro Output", isDirectory: true),
                profile: goProScan.selectedProfile ?? .genericNewDashcam,
                clips: goProScan.clips,
                filters: goProOriginalsFilters
            )
            guard goProOriginalsPlan.items.count == 10,
                  goProOriginalsPlan.items.allSatisfy({ $0.sourceFileCount == 1 }),
                  goProOriginalsPlan.items.filter({ $0.displayFilename.hasPrefix("GXAD") }).count == 6,
                  !goProOriginalsPlan.items.contains(where: { $0.displayFilename == "GXAD9565-9570.MP4" }),
                  goProOriginalsPlan.selectedBytes == 10 * 2048 else {
                print("VERIFY FAIL: GoPro originals-only plan should keep each loop clip separate, got \(goProOriginalsPlan.items.map(\.displayFilename).sorted())")
                return false
            }

            var goProBothFilters = goProFilters
            goProBothFilters.goProLoopGroupOutput = .originalsAndMerged
            let goProBothPlan = CopyPlanner().makePlan(
                sourceRoot: goProSource,
                destinationRoot: temp.appendingPathComponent("GoPro Output", isDirectory: true),
                profile: goProScan.selectedProfile ?? .genericNewDashcam,
                clips: goProScan.clips,
                filters: goProBothFilters
            )
            guard goProBothPlan.items.count == 11,
                  goProBothPlan.items.filter({ $0.sourceFileCount == 1 && $0.displayFilename.hasPrefix("GXAD") }).count == 6,
                  goProBothPlan.items.contains(where: { $0.displayFilename == "GXAD9565-9570.MP4" && $0.sourceFileCount == 6 }),
                  Set(goProBothPlan.items.map(\.id)).count == goProBothPlan.items.count,
                  Set(goProBothPlan.items.map(\.destinationURL)).count == goProBothPlan.items.count,
                  goProBothPlan.selectedBytes == 10 * 2048 + 6 * 2048 else {
                print("VERIFY FAIL: GoPro originals+merged plan should include each loop clip plus the merged clip, got \(goProBothPlan.items.map(\.displayFilename).sorted())")
                return false
            }

            guard DateFilterPreset.allCases == [.today, .yesterday, .lastThreeDays, .lastWeek, .allTime, .custom],
                  DateFilterPreset.lastThreeDays.label == "Last 3 days" else {
                print("VERIFY FAIL: date filter presets should include Last 3 days in order")
                return false
            }
            guard OutputOrganizationMode.allCases == [.oneFolder, .byClipType, .byDate, .byCamera],
                  OutputOrganizationMode.byClipType.label == "By clip type" else {
                print("VERIFY FAIL: output organization modes should include one folder, clip type, date, and camera")
                return false
            }

            let existingDestination = temp.appendingPathComponent("GoPro Existing Output", isDirectory: true)
            try FileManager.default.createDirectory(at: existingDestination.appendingPathComponent("Regular Recording", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 7, count: 64).write(to: existingDestination.appendingPathComponent("Regular Recording/GX010273.MP4"))
            let existingPlan = CopyPlanner().makePlan(
                sourceRoot: goProSource,
                destinationRoot: existingDestination,
                profile: goProScan.selectedProfile ?? .genericNewDashcam,
                clips: goProScan.clips,
                filters: goProFilters
            )
            guard existingPlan.items.filter(\.alreadyExistsAtDestination).map(\.displayFilename) == ["GX010273.MP4"],
                  existingPlan.items.filter({ !$0.alreadyExistsAtDestination }).count == existingPlan.items.count - 1 else {
                print("VERIFY FAIL: planner should flag only the file already present at the destination, got \(existingPlan.items.filter(\.alreadyExistsAtDestination).map(\.displayFilename))")
                return false
            }

            let goPro12Source = temp.appendingPathComponent("U3000PRO", isDirectory: true)
            try FileManager.default.createDirectory(at: goPro12Source.appendingPathComponent("DCIM/100GOPRO", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: goPro12Source.appendingPathComponent("MISC", isDirectory: true), withIntermediateDirectories: true)
            try Data("""
            {
            "firmware version":"H23.01.02.32.00",
            "camera type":"HERO12 Black",
            "wifi mac":"001122334455",
            "camera serial number":"C9999999999999",
            }
            """.utf8).write(to: goPro12Source.appendingPathComponent("MISC/version.txt"))
            try Data(repeating: 48, count: 2048).write(to: goPro12Source.appendingPathComponent("DCIM/100GOPRO/GX010001.MP4"))
            let goPro12Scan = try scanner.scan(sourceURL: goPro12Source, profiles: profiles)
            guard goPro12Scan.selectedProfile?.id == "gopro-hero-action-camera",
                  goPro12Scan.identifiedCamera?.manufacturer == "GoPro",
                  goPro12Scan.identifiedCamera?.model == "HERO12 Black",
                  goPro12Scan.identifiedCamera?.isSupported == false,
                  goPro12Scan.identifiedCamera?.evidence.contains(where: { $0.lowercased().contains("serial") || $0.lowercased().contains("wifi") }) == false,
                  goPro12Scan.clips.count == 1,
                  goPro12Scan.clips.first?.channel == "primary" else {
                print("VERIFY FAIL: generic GoPro version.txt support wrong: selected=\(goPro12Scan.selectedProfile?.id ?? "nil"), identified=\(String(describing: goPro12Scan.identifiedCamera))")
                return false
            }

            let unknownDeepSource = temp.appendingPathComponent("unknown-deep-camera", isDirectory: true)
            try FileManager.default.createDirectory(at: unknownDeepSource.appendingPathComponent("MEDIA/CLIPS/SESSION001/FRONT", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 47, count: 2048).write(to: unknownDeepSource.appendingPathComponent("MEDIA/CLIPS/SESSION001/FRONT/20260610_103000_front.MP4"))
            guard scanner.shouldShowMountedSource(unknownDeepSource, showAllVolumes: false) else {
                print("VERIFY FAIL: deep unknown camera media tree was filtered from sources")
                return false
            }
            let unknownDeepScan = try scanner.scan(sourceURL: unknownDeepSource, profiles: profiles)
            guard unknownDeepScan.selectedProfile?.id == "generic-new-dashcam",
                  unknownDeepScan.clips.count == 1,
                  unknownDeepScan.clips.first?.channel == "front",
                  unknownDeepScan.clips.first?.outputCategory == "Driving" else {
                print("VERIFY FAIL: deep unknown camera generic scan lost media metadata")
                return false
            }

            let unknownSiblingSource = temp.appendingPathComponent("unknown-sibling-family", isDirectory: true)
            try FileManager.default.createDirectory(at: unknownSiblingSource.appendingPathComponent("VIDEO", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 18, count: 1024).write(to: unknownSiblingSource.appendingPathComponent("VIDEO/20260609_141500_F.MP4"))
            try Data(repeating: 19, count: 1024).write(to: unknownSiblingSource.appendingPathComponent("VIDEO/20260609_141500_R.MP4"))
            let siblingPattern = FilenamePattern(
                rawPattern: "^(\\d{8})_(\\d{6})_([FR])\\.MP4$",
                regexPattern: "^(\\d{8})_(\\d{6})_([FR])\\.MP4$",
                modeMap: [:],
                channelMap: ["F": "front", "R": "rear"],
                timestampFormat: .yyyymmddHhmmss
            )
            let siblingProfiles = [
                DashcamProfile(
                    id: "examplecam-alpha",
                    manufacturer: "ExampleCam",
                    model: "Alpha",
                    status: "test",
                    confidence: "medium",
                    cameraType: nil,
                    folders: [ProfileFolder(path: "VIDEO", mode: "continuous", importable: true)],
                    filenamePatterns: [siblingPattern],
                    channels: ["F": "front", "R": "rear"],
                    detectionRules: [],
                    disqualifyingRules: [],
                    osdSpec: nil
                ),
                DashcamProfile(
                    id: "examplecam-beta",
                    manufacturer: "ExampleCam",
                    model: "Beta",
                    status: "test",
                    confidence: "medium",
                    cameraType: nil,
                    folders: [ProfileFolder(path: "VIDEO", mode: "continuous", importable: true)],
                    filenamePatterns: [siblingPattern],
                    channels: ["F": "front", "R": "rear"],
                    detectionRules: [],
                    disqualifyingRules: [],
                    osdSpec: nil
                )
            ]
            let unknownSiblingScan = try scanner.scan(sourceURL: unknownSiblingSource, profiles: siblingProfiles)
            guard unknownSiblingScan.selectedProfile?.id == "generic-new-dashcam" else {
                print("VERIFY FAIL: ambiguous sibling card selected exact model \(unknownSiblingScan.selectedProfile?.id ?? "nil")")
                return false
            }
            guard unknownSiblingScan.identifiedCamera == nil else {
                print("VERIFY FAIL: ambiguous sibling card should not identify exact camera")
                return false
            }
            guard unknownSiblingScan.clips.count == 2,
                  Set(unknownSiblingScan.clips.map(\.channel)) == ["front", "rear"],
                  unknownSiblingScan.clips.allSatisfy({ $0.outputCategory == "Driving" }) else {
                print("VERIFY FAIL: ambiguous sibling card generic import lost clip metadata")
                return false
            }
            guard unknownSiblingScan.diagnostics.contains(where: { $0.stage == "profile_selection_guard" && $0.outcome == "selected_generic_new_card" }) else {
                print("VERIFY FAIL: ambiguous sibling card did not record selection guard")
                return false
            }

            guard profiles.contains(where: { $0.id == "70mai-t800" && $0.maxChannels == 3 }),
                  profiles.contains(where: { $0.id == "70mai-x800" && $0.maxChannels == 2 }) else {
                print("VERIFY FAIL: 70mai T800/X800 profile missing or max channel metadata missing")
                return false
            }

            let t800LikeSource = temp.appendingPathComponent("70MAI_T800", isDirectory: true)
            for folder in ["Normal/Front", "Normal/Rear", "Normal/Cabin"] {
                try FileManager.default.createDirectory(at: t800LikeSource.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
            }
            try Data(repeating: 20, count: 1024).write(to: t800LikeSource.appendingPathComponent("Normal/Front/NO20260615-093309-000000F.MP4"))
            try Data(repeating: 21, count: 1024).write(to: t800LikeSource.appendingPathComponent("Normal/Rear/NO20260615-093309-000000R.MP4"))
            try Data(repeating: 22, count: 1024).write(to: t800LikeSource.appendingPathComponent("Normal/Cabin/NO20260615-093309-000000C.MP4"))
            let t800LikeScan = try scanner.scan(sourceURL: t800LikeSource, profiles: profiles)
            guard t800LikeScan.selectedProfile?.id == "70mai-t800" else {
                print("VERIFY FAIL: T800-like 3CH 70mai card was not recognized as T800: \(t800LikeScan.selectedProfile?.id ?? "nil")")
                return false
            }
            guard Set(t800LikeScan.clips.map(\.channel)) == ["front", "interior", "rear"],
                  t800LikeScan.clips.allSatisfy({ $0.outputCategory == "Driving" }) else {
                print("VERIFY FAIL: T800 profile import lost channels: \(Set(t800LikeScan.clips.map(\.channel)).sorted())")
                return false
            }

            let x800LikeSource = temp.appendingPathComponent("70MAI_X800", isDirectory: true)
            for folder in ["Normal/Front", "Normal/Rear", "Normal/.s_Front", "Parking/Front", "Parking/Rear", "Lapse/Front", "Lapse/Rear"] {
                try FileManager.default.createDirectory(at: x800LikeSource.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
            }
            try Data(repeating: 31, count: 1024).write(to: x800LikeSource.appendingPathComponent("Normal/Front/NO20260616-095000-000000F.MP4"))
            try Data(repeating: 32, count: 1024).write(to: x800LikeSource.appendingPathComponent("Normal/Rear/NO20260616-095000-000000R.MP4"))
            try Data(repeating: 33, count: 1024).write(to: x800LikeSource.appendingPathComponent("Parking/Front/PA20260616-095100-000001F.MP4"))
            try Data(repeating: 34, count: 1024).write(to: x800LikeSource.appendingPathComponent("Parking/Rear/PA20260616-095100-000001R.MP4"))
            try Data(repeating: 35, count: 1024).write(to: x800LikeSource.appendingPathComponent("Lapse/Front/LA20260616-095200-000002F.MP4"))
            try Data(repeating: 36, count: 1024).write(to: x800LikeSource.appendingPathComponent("Lapse/Rear/LA20260616-095200-000002R.MP4"))
            let x800LikeScan = try scanner.scan(sourceURL: x800LikeSource, profiles: profiles)
            guard x800LikeScan.selectedProfile?.id == "70mai-x800" else {
                print("VERIFY FAIL: X800-like 2CH 70mai card was not recognized as X800: \(x800LikeScan.selectedProfile?.id ?? "nil")")
                return false
            }
            guard x800LikeScan.identifiedCamera?.model == "4K Omni X800",
                  Set(x800LikeScan.clips.map(\.channel)) == ["front", "rear"],
                  x800LikeScan.clips.contains(where: { $0.mode == "parking_timelapse" }),
                  x800LikeScan.clips.contains(where: { $0.mode == "parking_motion_or_impact" }) else {
                let channels = Set(x800LikeScan.clips.map(\.channel)).sorted()
                let modes = Set(x800LikeScan.clips.map(\.mode)).sorted()
                print("VERIFY FAIL: X800 profile import lost identity, channels, or parking modes: identified=\(String(describing: x800LikeScan.identifiedCamera)), channels=\(channels), modes=\(modes)")
                return false
            }

            let elite9Source = temp.appendingPathComponent("BLACKVUE-ELITE-9", isDirectory: true)
            try FileManager.default.createDirectory(at: elite9Source.appendingPathComponent("BlackVue/Config", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: elite9Source.appendingPathComponent("BlackVue/Record", isDirectory: true), withIntermediateDirectories: true)
            try Data("model = ELITE 9\nversion = 1.010\nrev = 830\n".utf8).write(to: elite9Source.appendingPathComponent("BlackVue/Config/version.bin"))
            try Data("model = ELITE 9 v1.010(rev830)\nversion = 3.02\n".utf8).write(to: elite9Source.appendingPathComponent("BlackVue/Config/micom_version.bin"))
            try Data("model = ELITE 9 v1.010(rev830)\nversion = 1.000\n".utf8).write(to: elite9Source.appendingPathComponent("BlackVue/Config/smart_gsensor_version.bin"))
            try Data("EV_PARKING_MODE=0\nMOTIONSENSOR=4\nprivate_setting=not-for-diagnostics\n".utf8).write(
                to: elite9Source.appendingPathComponent("BlackVue/Config/config.ini")
            )
            for (index, filename) in [
                "20260913_185300_NF.mp4",
                "20260913_185300_NR.mp4",
                "20260913_185449_PF.mp4",
                "20260913_185449_PR.mp4",
                "20260913_185500_EF.mp4",
                "20260913_185500_ER.mp4",
                "20260913_185530_MF.mp4",
                "20260913_185530_MR.mp4",
                "20260913_185600_IF.mp4",
                "20260913_185600_IR.mp4"
            ].enumerated() {
                try Data(repeating: UInt8(31 + index), count: 1024).write(
                    to: elite9Source.appendingPathComponent("BlackVue/Record/\(filename)")
                )
            }
            let elite9Scan = try scanner.scanWithOSD(sourceURL: elite9Source, profiles: profiles)
            let elite9Modes = Dictionary(uniqueKeysWithValues: elite9Scan.clips.map { ($0.filename, $0.mode) })
            guard elite9Scan.selectedProfile?.id == "blackvue-elite-9",
                  elite9Scan.identifiedCamera?.model == "Elite 9",
                  elite9Scan.identifiedCamera?.isSupported == true,
                  elite9Modes["20260913_185300_NF.mp4"] == "normal",
                  elite9Modes["20260913_185449_PF.mp4"] == "parking_motion_detection",
                  elite9Modes["20260913_185449_PR.mp4"] == "parking_motion_detection",
                  elite9Modes["20260913_185500_EF.mp4"] == "event",
                  elite9Modes["20260913_185500_ER.mp4"] == "event",
                  elite9Modes["20260913_185530_MF.mp4"] == "manual",
                  elite9Modes["20260913_185530_MR.mp4"] == "manual",
                  elite9Modes["20260913_185600_IF.mp4"] == "parking_impact_detection",
                  elite9Modes["20260913_185600_IR.mp4"] == "parking_impact_detection" else {
                print("VERIFY FAIL: Elite 9 exact metadata or N/E/M/P/I classification regressed: profile=\(elite9Scan.selectedProfile?.id ?? "nil"), identified=\(String(describing: elite9Scan.identifiedCamera)), clips=\(elite9Modes)")
                return false
            }
            guard elite9Scan.diagnostics.contains(where: {
                $0.stage == "blackvue_parking_mode" &&
                    $0.outcome == "classified_from_safe_setting" &&
                    $0.detail.contains("motion_detection") &&
                    !$0.detail.contains("private_setting")
            }) else {
                print("VERIFY FAIL: Elite 9 motion-mode scan did not record safe BlackVue parking-mode evidence: \(elite9Scan.diagnostics)")
                return false
            }

            let mixedBlackVueFixtures: [(String, TimeInterval, Double, Bool)] = [
                // Motion cadence must remain recognizable when the microphone is off.
                ("20260913_185449_PF.mp4", 0, 60, false),
                ("20260913_185549_PF.mp4", 60, 60, false),
                ("20260913_185649_PF.mp4", 120, 60, false),
                ("20260914_090000_PF.mp4", 3_600, 60, false),
                ("20260914_093000_PF.mp4", 5_400, 60, false),
                ("20260914_100000_PF.mp4", 7_200, 60, false),
                ("20260915_120000_PF.mp4", 12_000, 60, false),
                ("20260916_120000_PF.mp4", 20_000, 60, true)
            ]
            let mixedBlackVueBaseTime = Date(timeIntervalSince1970: 1_789_000_000)
            let mixedBlackVueClips = mixedBlackVueFixtures.map { filename, timestamp, _, _ in
                ClipItem(
                    sourceURL: elite9Source.appendingPathComponent("BlackVue/Record/\(filename)"),
                    relativePath: "BlackVue/Record/\(filename)",
                    filename: filename,
                    mode: "parking_motion_or_timelapse",
                    channel: "front",
                    timestamp: mixedBlackVueBaseTime.addingTimeInterval(timestamp),
                    timestampSource: .filename,
                    size: 450_000_000,
                    extensionLowercased: "mp4",
                    excludedReason: nil,
                    inferredParkingPattern: nil
                )
            }
            let mixedBlackVueHints = Dictionary(uniqueKeysWithValues: zip(mixedBlackVueClips, mixedBlackVueFixtures).map { clip, fixture in
                (clip.relativePath, CardScanner.BlackVueParkingMediaHint(
                    durationSeconds: fixture.2,
                    hasAudio: fixture.3
                ))
            })
            let mixedBlackVueResult = scanner.inferBlackVueParkingPatterns(
                in: mixedBlackVueClips,
                configuredPattern: .timelapse,
                mediaHintsByRelativePath: mixedBlackVueHints
            )
            guard mixedBlackVueResult.inferredByRelativePath[mixedBlackVueClips[0].relativePath] == .motionDetection,
                  mixedBlackVueResult.inferredByRelativePath[mixedBlackVueClips[1].relativePath] == .motionDetection,
                  mixedBlackVueResult.inferredByRelativePath[mixedBlackVueClips[2].relativePath] == .motionDetection,
                  mixedBlackVueResult.inferredByRelativePath[mixedBlackVueClips[3].relativePath] == .timelapse,
                  mixedBlackVueResult.inferredByRelativePath[mixedBlackVueClips[4].relativePath] == .timelapse,
                  mixedBlackVueResult.inferredByRelativePath[mixedBlackVueClips[5].relativePath] == .timelapse,
                  mixedBlackVueResult.inferredByRelativePath[mixedBlackVueClips[6].relativePath] == nil,
                  mixedBlackVueResult.inferredByRelativePath[mixedBlackVueClips[7].relativePath] == .motionDetection,
                  mixedBlackVueResult.outcome == "classified_mixed_with_ambiguity" else {
                print("VERIFY FAIL: mixed BlackVue parking history did not preserve microphone-off motion cadence, time-lapse cadence, and ambiguity: \(mixedBlackVueResult)")
                return false
            }
            guard mixedBlackVueResult.detail.contains("audio absence alone is never classified") else {
                print("VERIFY FAIL: BlackVue parking diagnostics do not describe the microphone-off-safe evidence policy: \(mixedBlackVueResult.detail)")
                return false
            }

            try Data("EV_PARKING_MODE=1\nMOTIONSENSOR=4\nprivate_setting=not-for-diagnostics\n".utf8).write(
                to: elite9Source.appendingPathComponent("BlackVue/Config/config.ini")
            )
            let elite9TimelapseScan = try scanner.scan(sourceURL: elite9Source, profiles: profiles)
            let elite9TimelapseModes = Dictionary(uniqueKeysWithValues: elite9TimelapseScan.clips.map { ($0.filename, $0.mode) })
            guard elite9TimelapseModes["20260913_185449_PF.mp4"] == "parking_timelapse",
                  elite9TimelapseModes["20260913_185449_PR.mp4"] == "parking_timelapse",
                  elite9TimelapseModes["20260913_185600_IF.mp4"] == "parking_impact_detection",
                  elite9TimelapseModes["20260913_185600_IR.mp4"] == "parking_impact_detection" else {
                print("VERIFY FAIL: Elite 9 time-lapse setting did not classify P clips separately from I clips: \(elite9TimelapseModes)")
                return false
            }

            let elite10Source = temp.appendingPathComponent("BLACKVUE", isDirectory: true)
            guard let elite10Profile = profiles.first(where: { $0.id == "blackvue-elite-10" }),
                  elite10Profile.detectionRules.contains(where: { $0.path == "BlackVue/Config/version.bin" && $0.exists == true }) else {
                print("VERIFY FAIL: BlackVue Elite 10 profile did not load its safe-metadata detection rule: \(profiles.first(where: { $0.id == "blackvue-elite-10" }).map { "\($0.detectionRules)" } ?? "missing")")
                return false
            }
            try FileManager.default.createDirectory(at: elite10Source.appendingPathComponent("BlackVue/Config", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: elite10Source.appendingPathComponent("BlackVue/Record", isDirectory: true), withIntermediateDirectories: true)
            try Data("model = ELITE 10 v1.000(rev100)\nversion = 1.000\n".utf8).write(to: elite10Source.appendingPathComponent("BlackVue/Config/version.bin"))
            try Data("model = ELITE 10 v1.000(rev100)\n".utf8).write(to: elite10Source.appendingPathComponent("BlackVue/Config/micom_version.bin"))
            try Data("model = ELITE 10 v1.000(rev100)\n".utf8).write(to: elite10Source.appendingPathComponent("BlackVue/Config/smart_gsensor_version.bin"))
            try Data("EV_PARKING_MODE=1\n".utf8).write(to: elite10Source.appendingPathComponent("BlackVue/Config/config.ini"))
            try Data(repeating: 37, count: 1024).write(to: elite10Source.appendingPathComponent("BlackVue/Record/20260616_102800_NF.mp4"))
            try Data(repeating: 38, count: 1024).write(to: elite10Source.appendingPathComponent("BlackVue/Record/20260616_102800_NR.mp4"))
            try Data(repeating: 39, count: 1024).write(to: elite10Source.appendingPathComponent("BlackVue/Record/20260616_102900_IF.mp4"))
            try Data(repeating: 40, count: 1024).write(to: elite10Source.appendingPathComponent("BlackVue/Record/20260616_102900_IR.mp4"))
            try Data(repeating: 41, count: 1024).write(to: elite10Source.appendingPathComponent("BlackVue/Record/20260616_103000_PF.mp4"))
            try Data(repeating: 42, count: 1024).write(to: elite10Source.appendingPathComponent("BlackVue/Record/20260616_103000_PR.mp4"))
            try Data(repeating: 43, count: 1024).write(to: elite10Source.appendingPathComponent("BlackVue/Record/20260616_103100_MF.mp4"))
            try Data(repeating: 44, count: 1024).write(to: elite10Source.appendingPathComponent("BlackVue/Record/20260616_103100_MR.mp4"))
            let elite10Scan = try scanner.scan(sourceURL: elite10Source, profiles: profiles)
            guard elite10Scan.selectedProfile?.id == "blackvue-elite-10",
                  elite10Scan.identifiedCamera?.manufacturer == "BlackVue",
                  elite10Scan.identifiedCamera?.model == "Elite 10",
                  elite10Scan.identifiedCamera?.isSupported == true,
                  Set(elite10Scan.clips.map(\.channel)) == ["front", "rear"],
                  elite10Scan.clips.filter({ $0.relativePath.contains("_N") }).allSatisfy({ $0.mode == "normal" }),
                  elite10Scan.clips.filter({ $0.relativePath.contains("_M") }).allSatisfy({ $0.mode == "manual" }),
                  elite10Scan.clips.filter({ $0.relativePath.contains("_I") }).allSatisfy({ $0.mode == "parking_impact_detection" }),
                  elite10Scan.clips.filter({ $0.relativePath.contains("_P") }).allSatisfy({ $0.mode == "parking_timelapse" }) else {
                print("VERIFY FAIL: remote-card-shaped BlackVue Elite 10 scan did not select the exact profile or classify normal/impact F/R clips: profile=\(elite10Scan.selectedProfile?.id ?? "nil"), identified=\(String(describing: elite10Scan.identifiedCamera)), clips=\(elite10Scan.clips.map { "\($0.filename):\($0.mode):\($0.channel)" }.sorted())")
                return false
            }
            guard elite10Scan.diagnostics.contains(where: {
                $0.stage == "blackvue_config_metadata" &&
                    $0.outcome == "parsed_safe_fields" &&
                    $0.detail.localizedCaseInsensitiveContains("Elite 10")
            }),
            elite10Scan.diagnostics.contains(where: {
                $0.stage == "profile_scoring" &&
                    $0.outcome == "selected_initial" &&
                    $0.profileID == "blackvue-elite-10"
            }) else {
                print("VERIFY FAIL: BlackVue Elite 10 scan did not record metadata and exact-profile diagnostics: \(elite10Scan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }

            let dr970xLTEPlusSource = temp.appendingPathComponent("BLACKVUE-LTE-PLUS", isDirectory: true)
            try FileManager.default.createDirectory(at: dr970xLTEPlusSource.appendingPathComponent("BlackVue/Config", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: dr970xLTEPlusSource.appendingPathComponent("BlackVue/Record", isDirectory: true), withIntermediateDirectories: true)
            try Data("model = DR970X LTE Plus\nversion = 2.007\nrevision = 1584\n".utf8).write(to: dr970xLTEPlusSource.appendingPathComponent("BlackVue/Config/version.bin"))
            try Data("model = DR970X LTE Plus\nversion = 2.00\n".utf8).write(to: dr970xLTEPlusSource.appendingPathComponent("BlackVue/Config/micom_version.bin"))
            try Data(repeating: 41, count: 1024).write(to: dr970xLTEPlusSource.appendingPathComponent("BlackVue/Record/20260616_103000_NF.mp4"))
            try Data(repeating: 42, count: 1024).write(to: dr970xLTEPlusSource.appendingPathComponent("BlackVue/Record/20260616_103000_NR.mp4"))
            try Data(repeating: 43, count: 1024).write(to: dr970xLTEPlusSource.appendingPathComponent("BlackVue/Record/20260616_103100_PF.mp4"))
            try Data(repeating: 44, count: 1024).write(to: dr970xLTEPlusSource.appendingPathComponent("BlackVue/Record/20260616_103100_PR.mp4"))
            let dr970xLTEPlusScan = try scanner.scan(sourceURL: dr970xLTEPlusSource, profiles: profiles)
            guard dr970xLTEPlusScan.selectedProfile?.id == "blackvue-dr970x-lte-plus",
                  dr970xLTEPlusScan.identifiedCamera?.manufacturer == "BlackVue",
                  dr970xLTEPlusScan.identifiedCamera?.model == "DR970X LTE Plus",
                  dr970xLTEPlusScan.identifiedCamera?.isSupported == true,
                  Set(dr970xLTEPlusScan.clips.map(\.channel)) == ["front", "rear"],
                  dr970xLTEPlusScan.clips.filter({ $0.relativePath.contains("_N") }).allSatisfy({ $0.mode == "normal" }),
                  dr970xLTEPlusScan.clips.filter({ $0.relativePath.contains("_P") }).allSatisfy({
                      $0.mode == "parking_motion_or_timelapse" && $0.outputCategory == "Parking"
                  }),
                  dr970xLTEPlusScan.diagnostics.contains(where: {
                      $0.stage == "blackvue_parking_mode" && $0.outcome == "kept_ambiguous"
                  }) else {
                print("VERIFY FAIL: real-card-shaped DR970X LTE Plus scan did not select and classify the exact profile: profile=\(dr970xLTEPlusScan.selectedProfile?.id ?? "nil"), identified=\(String(describing: dr970xLTEPlusScan.identifiedCamera)), clips=\(dr970xLTEPlusScan.clips.map { "\($0.filename):\($0.mode):\($0.channel)" }.sorted()), diagnostics=\(dr970xLTEPlusScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }

            let untrainedThinkwareSource = temp.appendingPathComponent("THINKWARE", isDirectory: true)
            try FileManager.default.createDirectory(at: untrainedThinkwareSource.appendingPathComponent("SETTING/lang", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: untrainedThinkwareSource.appendingPathComponent("cont_rec", isDirectory: true), withIntermediateDirectories: true)
            try Data("Device Name:U3000PRO\nVersion:1.00\n".utf8).write(to: untrainedThinkwareSource.appendingPathComponent("SETTING/lang/ver.dat"))
            try Data(repeating: 39, count: 1024).write(to: untrainedThinkwareSource.appendingPathComponent("cont_rec/REC_20260616_103000_F.MP4"))
            let untrainedThinkwareScan = try scanner.scan(sourceURL: untrainedThinkwareSource, profiles: [])
            guard untrainedThinkwareScan.selectedProfile?.id == "generic-new-dashcam",
                  untrainedThinkwareScan.identifiedCamera?.manufacturer == "Thinkware",
                  untrainedThinkwareScan.identifiedCamera?.model == "U3000 Pro",
                  untrainedThinkwareScan.identifiedCamera?.isSupported == false,
                  untrainedThinkwareScan.diagnostics.contains(where: {
                      $0.stage == "safe_model_metadata" &&
                          $0.detail.contains("SETTING/lang/ver.dat") &&
                          $0.detail.contains("U3000PRO")
                  }) else {
                print("VERIFY FAIL: untrained Thinkware safe metadata should identify known catalog model while staying generic: profile=\(untrainedThinkwareScan.selectedProfile?.id ?? "nil"), identified=\(String(describing: untrainedThinkwareScan.identifiedCamera)), diagnostics=\(untrainedThinkwareScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }

            let firmwareOnlyThinkwareSource = temp.appendingPathComponent("THINKWARE-FIRMWARE", isDirectory: true)
            try FileManager.default.createDirectory(at: firmwareOnlyThinkwareSource.appendingPathComponent("cont_rec", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 41, count: 1024).write(to: firmwareOnlyThinkwareSource.appendingPathComponent("F200PRO_pkg.bin"))
            try Data(repeating: 42, count: 1024).write(to: firmwareOnlyThinkwareSource.appendingPathComponent("cont_rec/REC_20260616_103100_F.MP4"))
            let firmwareOnlyThinkwareScan = try scanner.scan(sourceURL: firmwareOnlyThinkwareSource, profiles: [])
            guard firmwareOnlyThinkwareScan.selectedProfile?.id == "generic-new-dashcam",
                  firmwareOnlyThinkwareScan.identifiedCamera?.manufacturer == "Thinkware",
                  firmwareOnlyThinkwareScan.identifiedCamera?.model == "F200 Pro",
                  firmwareOnlyThinkwareScan.identifiedCamera?.isSupported == false,
                  firmwareOnlyThinkwareScan.diagnostics.contains(where: {
                      $0.stage == "safe_model_metadata" &&
                          $0.detail.contains("F200PRO_pkg.bin") &&
                          $0.detail.contains("F200 Pro")
                  }) else {
                print("VERIFY FAIL: Thinkware model-coded firmware filename should identify an untrained model while staying generic")
                print("Firmware-only Thinkware profile: \(firmwareOnlyThinkwareScan.selectedProfile?.id ?? "nil")")
                print("Firmware-only Thinkware identified: \(String(describing: firmwareOnlyThinkwareScan.identifiedCamera))")
                print("Firmware-only Thinkware diagnostics: \(firmwareOnlyThinkwareScan.diagnostics.map { $0.stage + ":" + $0.outcome + ":" + $0.detail })")
                return false
            }

            let untrainedVantrueSource = temp.appendingPathComponent("VANTRUE", isDirectory: true)
            try FileManager.default.createDirectory(at: untrainedVantrueSource.appendingPathComponent("GPS", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: untrainedVantrueSource.appendingPathComponent("Normal", isDirectory: true), withIntermediateDirectories: true)
            try Data("placeholder=settings\n".utf8).write(to: untrainedVantrueSource.appendingPathComponent("GPS/E1PRO_Settings.ini"))
            try Data(repeating: 40, count: 1024).write(to: untrainedVantrueSource.appendingPathComponent("Normal/20260616_103100_00001_N_A.MP4"))
            let untrainedVantrueScan = try scanner.scan(sourceURL: untrainedVantrueSource, profiles: [])
            guard untrainedVantrueScan.selectedProfile?.id == "generic-new-dashcam",
                  untrainedVantrueScan.identifiedCamera?.manufacturer == "Vantrue",
                  untrainedVantrueScan.identifiedCamera?.model == "E1 Pro",
                  untrainedVantrueScan.identifiedCamera?.isSupported == false,
                  untrainedVantrueScan.diagnostics.contains(where: {
                      $0.stage == "safe_model_metadata" &&
                          $0.detail.contains("GPS/E1PRO_Settings.ini") &&
                          $0.detail.contains("E1 Pro")
                  }) else {
                print("VERIFY FAIL: untrained Vantrue model-coded settings filename should identify known catalog model while staying generic: profile=\(untrainedVantrueScan.selectedProfile?.id ?? "nil"), identified=\(String(describing: untrainedVantrueScan.identifiedCamera)), diagnostics=\(untrainedVantrueScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }

            let untrainedSonySource = temp.appendingPathComponent("SONY", isDirectory: true)
            try FileManager.default.createDirectory(at: untrainedSonySource.appendingPathComponent("PRIVATE/M4ROOT", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: untrainedSonySource.appendingPathComponent("DCIM/100MSDCF", isDirectory: true), withIntermediateDirectories: true)
            try Data(#"<MediaProfile><Properties><System systemKind="ILCE-7M3"/></Properties></MediaProfile>"#.utf8).write(to: untrainedSonySource.appendingPathComponent("PRIVATE/M4ROOT/MEDIAPRO.XML"))
            try Data(repeating: 41, count: 1024).write(to: untrainedSonySource.appendingPathComponent("DCIM/100MSDCF/A7300001.ARW"))
            let untrainedSonyScan = try scanner.scan(sourceURL: untrainedSonySource, profiles: [])
            guard untrainedSonyScan.selectedProfile?.id == "generic-new-dashcam",
                  untrainedSonyScan.identifiedCamera?.manufacturer == "Sony",
                  untrainedSonyScan.identifiedCamera?.model == "A7 III",
                  untrainedSonyScan.identifiedCamera?.isSupported == false,
                  untrainedSonyScan.diagnostics.contains(where: {
                      $0.stage == "safe_model_metadata" &&
                          $0.detail.contains("PRIVATE/M4ROOT/MEDIAPRO.XML") &&
                          $0.detail.contains("ILCE-7M3")
                  }) else {
                print("VERIFY FAIL: untrained Sony XML metadata should identify known catalog model while staying generic: profile=\(untrainedSonyScan.selectedProfile?.id ?? "nil"), identified=\(String(describing: untrainedSonyScan.identifiedCamera)), diagnostics=\(untrainedSonyScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }

            let untrainedMiofiveSource = temp.appendingPathComponent("MIOFIVE", isDirectory: true)
            try FileManager.default.createDirectory(at: untrainedMiofiveSource.appendingPathComponent("DCIM", isDirectory: true), withIntermediateDirectories: true)
            try Data("model=S1 Ultra\nversion=1.0.0\n".utf8).write(to: untrainedMiofiveSource.appendingPathComponent("version.txt"))
            try Data(repeating: 42, count: 1024).write(to: untrainedMiofiveSource.appendingPathComponent("DCIM/20260616_104000_F.MP4"))
            try Data(repeating: 43, count: 1024).write(to: untrainedMiofiveSource.appendingPathComponent("DCIM/20260616_104000_R.MP4"))
            let untrainedMiofiveScan = try scanner.scan(sourceURL: untrainedMiofiveSource, profiles: [])
            guard untrainedMiofiveScan.selectedProfile?.id == "generic-new-dashcam",
                  untrainedMiofiveScan.identifiedCamera?.manufacturer == "Miofive",
                  untrainedMiofiveScan.identifiedCamera?.model == "S1 Ultra",
                  untrainedMiofiveScan.identifiedCamera?.isSupported == false,
                  Set(untrainedMiofiveScan.clips.map(\.channel)) == ["front", "rear"],
                  untrainedMiofiveScan.diagnostics.contains(where: {
                      $0.stage == "safe_model_metadata" &&
                          $0.detail.contains("version.txt") &&
                          $0.detail.contains("S1 Ultra")
                  }) else {
                print("VERIFY FAIL: untrained Miofive S1 Ultra safe metadata should identify known catalog model while staying generic: profile=\(untrainedMiofiveScan.selectedProfile?.id ?? "nil"), identified=\(String(describing: untrainedMiofiveScan.identifiedCamera)), channels=\(Set(untrainedMiofiveScan.clips.map(\.channel)).sorted()), diagnostics=\(untrainedMiofiveScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }

            let untrainedWolfboxSource = temp.appendingPathComponent("WOLFBOX", isDirectory: true)
            try FileManager.default.createDirectory(at: untrainedWolfboxSource.appendingPathComponent("MOVIE", isDirectory: true), withIntermediateDirectories: true)
            try Data("camera model=G900 Pro\nfirmware version=1.0.0\n".utf8).write(to: untrainedWolfboxSource.appendingPathComponent("SYSTEM_INFO.TXT"))
            try Data(repeating: 44, count: 1024).write(to: untrainedWolfboxSource.appendingPathComponent("MOVIE/20260616_104100_F.MP4"))
            try Data(repeating: 45, count: 1024).write(to: untrainedWolfboxSource.appendingPathComponent("MOVIE/20260616_104100_R.MP4"))
            let untrainedWolfboxScan = try scanner.scan(sourceURL: untrainedWolfboxSource, profiles: [])
            guard untrainedWolfboxScan.selectedProfile?.id == "generic-new-dashcam",
                  untrainedWolfboxScan.identifiedCamera?.manufacturer == "Wolfbox",
                  untrainedWolfboxScan.identifiedCamera?.model == "G900 Pro",
                  untrainedWolfboxScan.identifiedCamera?.isSupported == false,
                  Set(untrainedWolfboxScan.clips.map(\.channel)) == ["front", "rear"],
                  untrainedWolfboxScan.diagnostics.contains(where: {
                      $0.stage == "known_catalog_capability_check" &&
                          $0.outcome == "observed_within_catalog_capability" &&
                          $0.detail.contains("front,rear")
                  }),
                  untrainedWolfboxScan.diagnostics.contains(where: {
                      $0.stage == "safe_model_metadata" &&
                          $0.detail.localizedCaseInsensitiveContains("system_info.txt") &&
                          $0.detail.contains("G900 Pro")
                  }) else {
                print("VERIFY FAIL: untrained Wolfbox G900 Pro safe metadata should identify known catalog model while staying generic: profile=\(untrainedWolfboxScan.selectedProfile?.id ?? "nil"), identified=\(String(describing: untrainedWolfboxScan.identifiedCamera)), channels=\(Set(untrainedWolfboxScan.clips.map(\.channel)).sorted()), diagnostics=\(untrainedWolfboxScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }

            let untrainedWolfboxTriProSource = temp.appendingPathComponent("WOLFBOX-TRIPRO", isDirectory: true)
            for folder in ["front_norm", "rear_norm", "cabin_norm"] {
                try FileManager.default.createDirectory(
                    at: untrainedWolfboxTriProSource.appendingPathComponent(folder, isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            try Data("camera model=G900\nfirmware version=1.0.0\n".utf8).write(to: untrainedWolfboxTriProSource.appendingPathComponent("SYSTEM_INFO.TXT"))
            try Data(repeating: 46, count: 1024).write(to: untrainedWolfboxTriProSource.appendingPathComponent("front_norm/20260616_104200_F.MP4"))
            try Data(repeating: 47, count: 1024).write(to: untrainedWolfboxTriProSource.appendingPathComponent("rear_norm/20260616_104200_R.MP4"))
            try Data(repeating: 48, count: 1024).write(to: untrainedWolfboxTriProSource.appendingPathComponent("cabin_norm/20260616_104200_I.MP4"))
            let untrainedWolfboxTriProScan = try scanner.scan(sourceURL: untrainedWolfboxTriProSource, profiles: [])
            guard untrainedWolfboxTriProScan.selectedProfile?.id == "generic-new-dashcam",
                  untrainedWolfboxTriProScan.identifiedCamera?.manufacturer == "Wolfbox",
                  untrainedWolfboxTriProScan.identifiedCamera?.model == "G900 TriPro Cabin",
                  untrainedWolfboxTriProScan.identifiedCamera?.isSupported == false,
                  Set(untrainedWolfboxTriProScan.clips.map(\.channel)) == ["front", "interior", "rear"],
                  untrainedWolfboxTriProScan.diagnostics.contains(where: {
                      $0.stage == "known_catalog_capability_check" &&
                          $0.outcome == "observed_within_catalog_capability" &&
                          $0.detail.contains("front,interior,rear")
                  }),
                  untrainedWolfboxTriProScan.diagnostics.contains(where: {
                      $0.stage == "safe_model_metadata" &&
                          $0.detail.contains("G900 TriPro Cabin")
                  }) else {
                print("VERIFY FAIL: untrained Wolfbox G900-family 3CH metadata should identify TriPro Cabin while staying generic: profile=\(untrainedWolfboxTriProScan.selectedProfile?.id ?? "nil"), identified=\(String(describing: untrainedWolfboxTriProScan.identifiedCamera)), channels=\(Set(untrainedWolfboxTriProScan.clips.map(\.channel)).sorted()), diagnostics=\(untrainedWolfboxTriProScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }

            let impossibleT800LikeSource = temp.appendingPathComponent("unknown-70mai-4ch-like", isDirectory: true)
            for folder in ["Normal/Front", "Normal/Rear", "Normal/Cabin", "Normal/Side"] {
                try FileManager.default.createDirectory(at: impossibleT800LikeSource.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
            }
            try Data(repeating: 27, count: 1024).write(to: impossibleT800LikeSource.appendingPathComponent("Normal/Front/NO20260615-093309-000000F.MP4"))
            try Data(repeating: 28, count: 1024).write(to: impossibleT800LikeSource.appendingPathComponent("Normal/Rear/NO20260615-093309-000000R.MP4"))
            try Data(repeating: 29, count: 1024).write(to: impossibleT800LikeSource.appendingPathComponent("Normal/Cabin/NO20260615-093309-000000C.MP4"))
            try Data(repeating: 30, count: 1024).write(to: impossibleT800LikeSource.appendingPathComponent("Normal/Side/NO20260615-093309-000000D.MP4"))
            let impossibleT800LikeScan = try scanner.scan(sourceURL: impossibleT800LikeSource, profiles: profiles)
            guard impossibleT800LikeScan.selectedProfile?.id == "generic-new-dashcam" else {
                print("VERIFY FAIL: impossible 4CH 70mai-style card selected exact profile \(impossibleT800LikeScan.selectedProfile?.id ?? "nil")")
                return false
            }
            guard impossibleT800LikeScan.diagnostics.contains(where: {
                $0.stage == "profile_selection_guard" &&
                    $0.outcome == "selected_generic_new_card" &&
                    ($0.detail.contains("exceeds") || $0.detail.contains("outside"))
            }) else {
                print("VERIFY FAIL: impossible 4CH 70mai-style card did not record extra-channel guard")
                return false
            }

            let knownVolumeLabelSource = temp.appendingPathComponent("70mai A800", isDirectory: true)
            try FileManager.default.createDirectory(at: knownVolumeLabelSource.appendingPathComponent("Normal", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 23, count: 1024).write(to: knownVolumeLabelSource.appendingPathComponent("Normal/NO20260615-093309-000000F.MP4"))
            let knownVolumeLabelScan = try scanner.scan(sourceURL: knownVolumeLabelSource, profiles: [])
            guard knownVolumeLabelScan.selectedProfile?.id == "generic-new-dashcam",
                  knownVolumeLabelScan.identifiedCamera == nil,
                  knownVolumeLabelScan.diagnostics.contains(where: {
                      $0.stage == "known_catalog_volume_hint" &&
                          $0.outcome == "matched_known_model_label" &&
                          $0.detail.contains("70mai A800")
                  }),
                  knownVolumeLabelScan.diagnostics.contains(where: {
                      $0.stage == "known_catalog_capability_check" &&
                          $0.outcome == "observed_within_catalog_capability" &&
                          $0.detail.contains("supports up to 2 channel")
                  }) else {
                print("VERIFY FAIL: known volume label should create a private 70mai A800 hint without selecting a profile")
                return false
            }

            let impossibleKnownVolumeLabelSource = temp.appendingPathComponent("70mai A800", isDirectory: true)
            try FileManager.default.removeItem(at: knownVolumeLabelSource)
            try FileManager.default.createDirectory(at: impossibleKnownVolumeLabelSource.appendingPathComponent("Normal/Front", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: impossibleKnownVolumeLabelSource.appendingPathComponent("Normal/Rear", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: impossibleKnownVolumeLabelSource.appendingPathComponent("Normal/Cabin", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 24, count: 1024).write(to: impossibleKnownVolumeLabelSource.appendingPathComponent("Normal/Front/NO20260615-093309-000000F.MP4"))
            try Data(repeating: 25, count: 1024).write(to: impossibleKnownVolumeLabelSource.appendingPathComponent("Normal/Rear/NO20260615-093309-000000R.MP4"))
            try Data(repeating: 26, count: 1024).write(to: impossibleKnownVolumeLabelSource.appendingPathComponent("Normal/Cabin/NO20260615-093309-000000C.MP4"))
            let impossibleKnownVolumeLabelScan = try scanner.scan(sourceURL: impossibleKnownVolumeLabelSource, profiles: [])
            guard impossibleKnownVolumeLabelScan.selectedProfile?.id == "generic-new-dashcam",
                  impossibleKnownVolumeLabelScan.identifiedCamera == nil,
                  impossibleKnownVolumeLabelScan.diagnostics.contains(where: {
                      $0.stage == "known_catalog_capability_check" &&
                          $0.outcome == "observed_exceeds_catalog_capability" &&
                          $0.detail.contains("70mai A800 supports up to 2 channel") &&
                          $0.detail.contains("card shows 3 observed channel role") &&
                          $0.detail.contains("front,interior,rear")
                  }) else {
                print("VERIFY FAIL: catalog max-channel capability should flag impossible 70mai A800 evidence")
                return false
            }

            var unknownFilters = FilterState()
            unknownFilters.selectedModes = Set(unknownScan.clips.map(\.mode))
            unknownFilters.selectedChannels = Set(unknownScan.clips.map(\.channel))
            unknownFilters.includePhotos = true
            let unknownPlan = CopyPlanner().makePlan(
                sourceRoot: unknownSource,
                destinationRoot: destination,
                profile: unknownScan.selectedProfile ?? .genericNewDashcam,
                clips: unknownScan.clips,
                filters: unknownFilters
            )
            guard unknownPlan.items.contains(where: { $0.destinationURL.path.contains("/Driving/") && $0.destinationURL.lastPathComponent == "NO_DATE_FRONT.AVI" }) else {
                print("VERIFY FAIL: unsupported AVI was not planned in the Driving folder")
                return false
            }
            guard !unknownPlan.items.contains(where: { $0.destinationURL.path.contains("/rough-2026-06-07/") || $0.destinationURL.path.contains("/camera-clock-suspect-2012-01-01/") }) else {
                print("VERIFY FAIL: unsupported plan still creates date folders")
                return false
            }
            guard unknownPlan.items.contains(where: { $0.destinationURL.path.contains("/Parking/") && $0.destinationURL.lastPathComponent == "20120101_010101_F.TS" }) else {
                print("VERIFY FAIL: suspect camera-clock TS was not planned in the Parking folder")
                return false
            }
            var unknownDateFolderFilters = unknownFilters
            unknownDateFolderFilters.outputOrganizationMode = .byDate
            let unknownDateFolderPlan = CopyPlanner().makePlan(
                sourceRoot: unknownSource,
                destinationRoot: destination,
                profile: unknownScan.selectedProfile ?? .genericNewDashcam,
                clips: unknownScan.clips,
                filters: unknownDateFolderFilters
            )
            guard unknownDateFolderPlan.items.contains(where: { $0.destinationURL.path.contains("/rough-2026-06-07/") && $0.destinationURL.lastPathComponent == "NO_DATE_FRONT.AVI" }),
                  unknownDateFolderPlan.items.contains(where: { $0.destinationURL.path.contains("/camera-clock-suspect-2012-01-01/") && $0.destinationURL.lastPathComponent == "20120101_010101_F.TS" }) else {
                print("VERIFY FAIL: date organization should label rough and suspicious unknown-card timestamps")
                return false
            }
            var unknownCameraFolderFilters = unknownFilters
            unknownCameraFolderFilters.outputOrganizationMode = .byCamera
            let unknownCameraFolderPlan = CopyPlanner().makePlan(
                sourceRoot: unknownSource,
                destinationRoot: destination,
                profile: unknownScan.selectedProfile ?? .genericNewDashcam,
                clips: unknownScan.clips,
                filters: unknownCameraFolderFilters
            )
            guard unknownCameraFolderPlan.items.allSatisfy({ $0.destinationURL.path.contains("/unsupported-card/") }) else {
                print("VERIFY FAIL: generic camera organization should fall back to the source folder name")
                return false
            }
            var dateFilteredUnknownFilters = unknownFilters
            dateFilteredUnknownFilters.useStartDate = true
            dateFilteredUnknownFilters.useEndDate = true
            let futureFilterDate = Calendar.current.date(from: DateComponents(year: 2030, month: 1, day: 1)) ?? Date()
            dateFilteredUnknownFilters.startDate = futureFilterDate
            dateFilteredUnknownFilters.endDate = futureFilterDate
            let dateFilteredUnknownPlan = CopyPlanner().makePlan(
                sourceRoot: unknownSource,
                destinationRoot: destination,
                profile: unknownScan.selectedProfile ?? .genericNewDashcam,
                clips: unknownScan.clips,
                filters: dateFilteredUnknownFilters
            )
            guard dateFilteredUnknownPlan.items.contains(where: { $0.clip.filename == "20120101_010101_F.TS" }) else {
                print("VERIFY FAIL: date filter dropped a suspicious camera-clock clip")
                return false
            }

            let parkingPatternSource = temp.appendingPathComponent("parking-patterns", isDirectory: true)
            let parkingSamples: [(String, [String])] = [
                ("Parking/Mixed", ["20260608_100000_F.MP4", "20260608_100100_F.MP4", "20260608_100200_F.MP4", "20260608_100300_F.MP4", "20260608_101900_F.MP4", "20260608_124400_F.MP4"]),
                ("Parking/Lapse", ["20260608_110000_F.MP4", "20260608_111000_F.MP4", "20260608_112000_F.MP4", "20260608_113000_F.MP4"]),
                ("Movie/RO", ["20260608_130000_000100PF.MP4"])
            ]
            for (folder, filenames) in parkingSamples {
                try FileManager.default.createDirectory(at: parkingPatternSource.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
                for filename in filenames {
                    try Data(repeating: 17, count: 2048).write(to: parkingPatternSource.appendingPathComponent("\(folder)/\(filename)"))
                }
            }
            let parkingPatternScan = try scanner.scan(sourceURL: parkingPatternSource, profiles: profiles)
            let inferredPatterns = Set(parkingPatternScan.clips.compactMap(\.inferredParkingPattern))
            guard inferredPatterns == [.continuousLowBitrate, .timelapse, .motionDetection, .impactDetection] else {
                print("VERIFY FAIL: parking pattern inference wrong: \(inferredPatterns.map(\.rawValue).sorted())")
                return false
            }
            let inferredDisplayModes = Set(parkingPatternScan.clips.map(\.displayMode))
            guard inferredDisplayModes == ["Parking Continuous / Low Bitrate", "Parking Impact Detection", "Parking Motion Detection", "Parking Timelapse"] else {
                print("VERIFY FAIL: parking pattern display modes wrong: \(inferredDisplayModes.sorted())")
                return false
            }
            let inferredRawModes = Set(parkingPatternScan.clips.map(\.mode))
            guard inferredRawModes == ["parking_continuous_low_bitrate", "parking_impact_detection", "parking_motion_detection", "parking_timelapse"] else {
                print("VERIFY FAIL: parking pattern raw modes wrong: \(inferredRawModes.sorted())")
                return false
            }

            let miofiveRealCardSource = temp.appendingPathComponent("miofive-s1-ultra-real-card-shape", isDirectory: true)
            for folder in ["CarDV/Movie/Normal", "CarDV/Movie/Park", "LOG/DEVLOG"] {
                try FileManager.default.createDirectory(at: miofiveRealCardSource.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
            }
            try Data(repeating: 41, count: 1024).write(to: miofiveRealCardSource.appendingPathComponent("CarDV/Movie/Normal/043025_014447_000003A.MP4"))
            try Data(repeating: 42, count: 1024).write(to: miofiveRealCardSource.appendingPathComponent("CarDV/Movie/Normal/043025_014450_000004B.MP4"))
            try Data(repeating: 43, count: 1024).write(to: miofiveRealCardSource.appendingPathComponent("CarDV/Movie/Park/043025_015337_000017A.MP4"))
            try Data(repeating: 44, count: 1024).write(to: miofiveRealCardSource.appendingPathComponent("CarDV/Movie/Park/043025_015340_000018B.MP4"))
            try "7,2025-04-30T01:53:44\n6,2025-04-30T01:54:38\n".data(using: .utf8)?.write(to: miofiveRealCardSource.appendingPathComponent("LOG/DEVLOG/dev_20250430_015344.log"))
            let miofiveRealCardScan = try scanner.scan(sourceURL: miofiveRealCardSource, profiles: profiles)
            guard miofiveRealCardScan.selectedProfile?.id == "generic-new-dashcam",
                  miofiveRealCardScan.identifiedCamera == nil,
                  Set(miofiveRealCardScan.clips.map(\.channel)) == ["channel_a", "channel_b"],
                  miofiveRealCardScan.clips.contains(where: { $0.relativePath.contains("CarDV/Movie/Park/") && $0.mode == "parking_motion_or_impact" }),
                  miofiveRealCardScan.diagnostics.contains(where: {
                      $0.stage == "parking_pattern_inference" &&
                          $0.detail.contains("CarDV/Movie/Park") &&
                          $0.detail.contains("motion_or_impact")
                  }),
                  miofiveRealCardScan.diagnostics.contains(where: {
                      $0.stage == "generic_card_shape_hint" &&
                          $0.detail.contains("Miofive") &&
                          $0.detail.contains("CarDV/Movie")
                  }) else {
                print("VERIFY FAIL: Miofive S1 Ultra real-card-shaped generic scan did not preserve A/B channels and ambiguous parking impact mode: profile=\(miofiveRealCardScan.selectedProfile?.id ?? "nil"), identified=\(String(describing: miofiveRealCardScan.identifiedCamera)), channels=\(Set(miofiveRealCardScan.clips.map(\.channel)).sorted()), modes=\(Set(miofiveRealCardScan.clips.map(\.mode)).sorted()), diagnostics=\(miofiveRealCardScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }

            let wolfboxRealCardSource = temp.appendingPathComponent("wolfbox-g900-pro-real-card-shape", isDirectory: true)
            for folder in ["front_norm", "rear_norm", "front_emer", "rear_emer", "front_photo", "rear_photo"] {
                try FileManager.default.createDirectory(
                    at: wolfboxRealCardSource.appendingPathComponent(folder, isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            try Data(repeating: 61, count: 1024).write(to: wolfboxRealCardSource.appendingPathComponent("front_norm/20260616120000_0001_F.MP4"))
            try Data(repeating: 62, count: 1024).write(to: wolfboxRealCardSource.appendingPathComponent("rear_norm/20260616120000_0001_R.MP4"))
            try Data(repeating: 63, count: 1024).write(to: wolfboxRealCardSource.appendingPathComponent("front_emer/20260616120500_0002_F.MP4"))
            try Data(repeating: 64, count: 1024).write(to: wolfboxRealCardSource.appendingPathComponent("rear_emer/20260616120500_0002_R.MP4"))
            try Data(repeating: 65, count: 1024).write(to: wolfboxRealCardSource.appendingPathComponent("front_photo/.PreAllocFile_00"))
            try Data(repeating: 66, count: 1024).write(to: wolfboxRealCardSource.appendingPathComponent("rear_photo/.PreAllocFile_00"))
            try Data("Wolfbox GPS Player\n".utf8).write(to: wolfboxRealCardSource.appendingPathComponent("GPS_Player.txt"))
            let wolfboxRealCardScan = try scanner.scan(sourceURL: wolfboxRealCardSource, profiles: profiles)
            guard wolfboxRealCardScan.selectedProfile?.id == "generic-new-dashcam",
                  wolfboxRealCardScan.identifiedCamera == nil,
                  Set(wolfboxRealCardScan.clips.map(\.channel)) == ["front", "rear"],
                  wolfboxRealCardScan.clips.contains(where: { $0.relativePath.hasPrefix("front_emer/") && $0.mode == "driving_event" }),
                  wolfboxRealCardScan.clips.contains(where: { $0.relativePath.hasPrefix("rear_emer/") && $0.outputCategory == "Protected" }),
                  wolfboxRealCardScan.diagnostics.contains(where: {
                      $0.stage == "generic_card_shape_hint" &&
                          $0.detail.contains("Wolfbox") &&
                          $0.detail.contains("front_norm") &&
                          $0.detail.contains("front_emer")
                  }) else {
                print("VERIFY FAIL: Wolfbox G900 Pro real-card-shaped generic scan did not preserve front/rear channels and driving emergency mode: profile=\(wolfboxRealCardScan.selectedProfile?.id ?? "nil"), identified=\(String(describing: wolfboxRealCardScan.identifiedCamera)), channels=\(Set(wolfboxRealCardScan.clips.map(\.channel)).sorted()), modes=\(Set(wolfboxRealCardScan.clips.map(\.mode)).sorted()), categories=\(Set(wolfboxRealCardScan.clips.map(\.outputCategory)).sorted()), diagnostics=\(wolfboxRealCardScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }

            let wolfboxSecondCardSource = temp.appendingPathComponent("wolfbox-g900-pro-second-test-card", isDirectory: true)
            for folder in ["front_norm", "rear_norm", "front_emer", "rear_emer", "front_photo", "rear_photo"] {
                try FileManager.default.createDirectory(
                    at: wolfboxSecondCardSource.appendingPathComponent(folder, isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            for stamp in ["134004", "134104", "134204", "134304", "134410"] {
                try createSparseFile(
                    at: wolfboxSecondCardSource.appendingPathComponent("front_norm/2026_06_16_\(stamp)_00_F.MP4"),
                    size: stamp == "134410" ? 80_000_000 : 251_000_000
                )
                try createSparseFile(
                    at: wolfboxSecondCardSource.appendingPathComponent("rear_norm/2026_06_16_\(stamp)_00_R.MP4"),
                    size: stamp == "134410" ? 40_000_000 : 104_000_000
                )
            }
            try createSparseFile(
                at: wolfboxSecondCardSource.appendingPathComponent("front_emer/2026_06_16_133935_02_F.MP4"),
                size: 125_829_120
            )
            try createSparseFile(
                at: wolfboxSecondCardSource.appendingPathComponent("rear_emer/2026_06_16_133935_02_R.MP4"),
                size: 62_914_560
            )
            for stamp in ["134455", "134539"] {
                try createSparseFile(
                    at: wolfboxSecondCardSource.appendingPathComponent("front_emer/2026_06_16_\(stamp)_02_F.MP4"),
                    size: 83_886_080
                )
                try createSparseFile(
                    at: wolfboxSecondCardSource.appendingPathComponent("rear_emer/2026_06_16_\(stamp)_02_R.MP4"),
                    size: 41_943_040
                )
            }
            try createSparseFile(
                at: wolfboxSecondCardSource.appendingPathComponent("front_norm/2026_06_16_134605_00_F.MP4"),
                size: 80_000_000
            )
            try createSparseFile(
                at: wolfboxSecondCardSource.appendingPathComponent("rear_norm/2026_06_16_134605_00_R.MP4"),
                size: 40_000_000
            )
            for stamp in ["134614", "141614", "144614", "151614"] {
                try createSparseFile(
                    at: wolfboxSecondCardSource.appendingPathComponent("front_norm/2026_06_16_\(stamp)_00_F.MP4"),
                    size: 230_000_000
                )
                try createSparseFile(
                    at: wolfboxSecondCardSource.appendingPathComponent("rear_norm/2026_06_16_\(stamp)_00_R.MP4"),
                    size: 310_000_000
                )
            }
            let wolfboxSecondCardScan = try scanner.scan(sourceURL: wolfboxSecondCardSource, profiles: profiles)
            let wolfboxSecondModes = Dictionary(
                wolfboxSecondCardScan.clips.map { ($0.relativePath, $0.mode) },
                uniquingKeysWith: { current, _ in current }
            )
            guard wolfboxSecondCardScan.selectedProfile?.id == "generic-new-dashcam",
                  wolfboxSecondModes["front_emer/2026_06_16_133935_02_F.MP4"] == "driving_event",
                  wolfboxSecondModes["rear_emer/2026_06_16_133935_02_R.MP4"] == "driving_event",
                  wolfboxSecondModes["front_emer/2026_06_16_134455_02_F.MP4"] == "parking_impact_detection",
                  wolfboxSecondModes["rear_emer/2026_06_16_134455_02_R.MP4"] == "parking_impact_detection",
                  wolfboxSecondModes["front_emer/2026_06_16_134539_02_F.MP4"] == "parking_impact_detection",
                  wolfboxSecondModes["rear_emer/2026_06_16_134539_02_R.MP4"] == "parking_impact_detection",
                  wolfboxSecondModes["front_norm/2026_06_16_134614_00_F.MP4"] == "parking_timelapse",
                  wolfboxSecondModes["rear_norm/2026_06_16_134614_00_R.MP4"] == "parking_timelapse",
                  wolfboxSecondModes["front_norm/2026_06_16_151614_00_F.MP4"] == "parking_timelapse",
                  wolfboxSecondCardScan.diagnostics.contains(where: { $0.stage == "wolfbox_context_inference" }) else {
                print("VERIFY FAIL: Wolfbox second-card context inference failed: modes=\(wolfboxSecondModes), diagnostics=\(wolfboxSecondCardScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }
            let wolfboxLearningSnapshot = MainActor.assumeIsolated { () -> FeedbackScanSnapshot? in
                let viewModel = TransferViewModel()
                viewModel.profiles = profiles
                viewModel.loadScanResultForVerification(
                    source: MountedSource(url: wolfboxRealCardSource, name: "NO NAME"),
                    scanResult: wolfboxRealCardScan
                )
                return viewModel.makeFeedbackScanSnapshot()
            }
            guard let wolfboxLearningSnapshot,
                  wolfboxLearningSnapshot.scannedFiles > 0,
                  !wolfboxLearningSnapshot.directorySummaries.isEmpty,
                  wolfboxLearningSnapshot.directorySummaries.allSatisfy({ CardLearningPaths.acceptedFolder($0.path) != nil }),
                  wolfboxLearningSnapshot.folderSamples.isEmpty,
                  wolfboxLearningSnapshot.sampleRelativePaths.isEmpty else {
                print("VERIFY FAIL: Wolfbox learning snapshot did not preserve statistics while redacting paths")
                return false
            }
            let genericManualSelectionClipCount = MainActor.assumeIsolated { () -> Int in
                let viewModel = TransferViewModel()
                viewModel.profiles = profiles
                viewModel.loadScanResultForVerification(
                    source: MountedSource(url: wolfboxRealCardSource, name: "NO NAME"),
                    scanResult: wolfboxRealCardScan
                )
                viewModel.selectProfile(.genericNewDashcam)
                return viewModel.clips.count
            }
            guard genericManualSelectionClipCount == wolfboxRealCardScan.clips.count,
                  genericManualSelectionClipCount > 0 else {
                print("VERIFY FAIL: choosing a submitted catalog-only camera discarded generic scan results")
                return false
            }
            let submittedManualSelectorState = MainActor.assumeIsolated { () -> (wolfboxModels: [String], wolfboxManual: Bool, wolfboxDetails: Bool, miofiveModels: [String], miofiveManual: Bool, miofiveDetails: Bool) in
                let viewModel = TransferViewModel()
                viewModel.profiles = profiles
                let wolfboxGroup = viewModel.cameraModelsByBrand.first { $0.brand == "Wolfbox" }
                let g900Pro = wolfboxGroup?.models.first { $0.model == "G900 Pro" }
                let miofiveGroup = viewModel.cameraModelsByBrand.first { $0.brand == "Miofive" }
                let s1Ultra = miofiveGroup?.models.first { $0.model == "S1 Ultra" }
                return (
                    wolfboxGroup?.models.map(\.model) ?? [],
                    g900Pro?.isCatalogOnly == true && g900Pro?.profile == nil,
                    g900Pro?.knownModel?.channelSensors["front"] == "Sony STARVIS 2 IMX678" &&
                        g900Pro?.knownModel?.channelResolutions["rear"] == "2.5K" &&
                        g900Pro?.knownModel?.parkingModes.isEmpty == false,
                    miofiveGroup?.models.map(\.model) ?? [],
                    s1Ultra?.isCatalogOnly == true && s1Ultra?.profile == nil,
                    s1Ultra?.knownModel?.channels == 2 &&
                        s1Ultra?.knownModel?.channelResolutions["front"] == "4K30" &&
                        s1Ultra?.knownModel?.parkingModes.isEmpty == false
                )
            }
            guard submittedManualSelectorState.wolfboxModels.contains("G900 Pro"),
                  submittedManualSelectorState.wolfboxModels.contains("G850"),
                  submittedManualSelectorState.wolfboxManual,
                  submittedManualSelectorState.wolfboxDetails,
                  submittedManualSelectorState.miofiveModels.contains("S1 Ultra"),
                  submittedManualSelectorState.miofiveModels.contains("S1 Pro"),
                  submittedManualSelectorState.miofiveManual,
                  submittedManualSelectorState.miofiveDetails else {
                print("VERIFY FAIL: the picker should include submitted and catalog-only models while retaining structured technical details: \(submittedManualSelectorState)")
                return false
            }
            let identifiedWolfboxSelectorState = MainActor.assumeIsolated { () -> (hasBrand: Bool, models: [String], hasG900Pro: Bool, isCatalogOnly: Bool) in
                let viewModel = TransferViewModel()
                viewModel.profiles = profiles
                viewModel.loadScanResultForVerification(
                    source: MountedSource(url: untrainedWolfboxSource, name: "WOLFBOX"),
                    scanResult: untrainedWolfboxScan
                )
                let wolfboxGroup = viewModel.cameraModelsByBrand.first { $0.brand == "Wolfbox" }
                let models = wolfboxGroup?.models.map(\.model) ?? []
                let g900Pro = wolfboxGroup?.models.first { $0.model == "G900 Pro" }
                return (
                    wolfboxGroup != nil,
                    models,
                    g900Pro != nil,
                    g900Pro?.isCatalogOnly == true && g900Pro?.profile == nil
                )
            }
            guard identifiedWolfboxSelectorState.hasBrand,
                  identifiedWolfboxSelectorState.models.contains("G900 Pro"),
                  identifiedWolfboxSelectorState.models.contains("G900 TriPro Cabin"),
                  identifiedWolfboxSelectorState.hasG900Pro,
                  identifiedWolfboxSelectorState.isCatalogOnly else {
                print("VERIFY FAIL: all known Wolfbox models should remain selectable while the identified untrained model stays catalog-only: \(identifiedWolfboxSelectorState)")
                return false
            }

            let genericShapeFixtures: [(name: String, manufacturer: String, folders: [String], files: [String])] = [
                (
                    "garmin-generic-shape",
                    "Garmin",
                    ["DCIM/100EVENT", "DCIM/101PHOTO", "DCIM/102SAVED", "DCIM/103PARKM", "DCIM/104UNSVD"],
                    ["DCIM/104UNSVD/20260616_120000.MP4"]
                ),
                (
                    "nextbase-generic-shape",
                    "Nextbase",
                    ["Video", "Protected", "Photo"],
                    ["Video/20260616_120000.MP4", "Protected/20260616_120100.MP4"]
                ),
                (
                    "viofo-generic-shape",
                    "VIOFO",
                    ["DCIM/Movie/RO", "DCIM/Movie/Parking", "DCIM/Photo"],
                    ["DCIM/Movie/20260616_120000_F.MP4", "DCIM/Movie/Parking/20260616_120100_F.MP4"]
                ),
                (
                    "thinkware-generic-shape",
                    "Thinkware",
                    ["cont_rec", "evt_rec", "motion_timelapse_rec", "parking_rec", "manual_rec", "SETTING"],
                    ["cont_rec/20260616_120000_F.MP4", "parking_rec/20260616_120100_F.MP4"]
                ),
                (
                    "ddpai-generic-shape",
                    "DDPAI",
                    ["DCIM/NormalVideo", "DCIM/EventVideo", "DCIM/ParkingVideo", "DCIM/Photo"],
                    ["DCIM/NormalVideo/20260616_120000.mp4", "DCIM/ParkingVideo/20260616_120100.mp4"]
                ),
                (
                    "tesla-generic-shape",
                    "Tesla",
                    ["TeslaCam/RecentClips", "TeslaCam/SavedClips/2026-06-16_120000", "TeslaCam/SentryClips/2026-06-16_130000"],
                    [
                        "TeslaCam/RecentClips/2026-06-16_115900-front.mp4",
                        "TeslaCam/SavedClips/2026-06-16_120000/2026-06-16_120000-left_repeater.mp4",
                        "TeslaCam/SentryClips/2026-06-16_130000/2026-06-16_130000-right_repeater.mp4",
                        "TeslaCam/SentryClips/2026-06-16_130000/event.json",
                        "TeslaCam/SentryClips/2026-06-16_130000/thumb.png"
                    ]
                )
            ]

            for fixture in genericShapeFixtures {
                let source = temp.appendingPathComponent(fixture.name, isDirectory: true)
                for folder in fixture.folders {
                    try FileManager.default.createDirectory(
                        at: source.appendingPathComponent(folder, isDirectory: true),
                        withIntermediateDirectories: true
                    )
                }
                for file in fixture.files {
                    try Data(repeating: 51, count: 1024).write(to: source.appendingPathComponent(file))
                }

                let shapeScan = try scanner.scan(sourceURL: source, profiles: profiles)
                guard shapeScan.diagnostics.contains(where: {
                    $0.stage == "generic_card_shape_hint" &&
                        $0.detail.localizedCaseInsensitiveContains(fixture.manufacturer)
                }) else {
                    print("VERIFY FAIL: \(fixture.manufacturer) generic card-shape hint missing: \(shapeScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                    return false
                }
            }

            let teslaSixSource = temp.appendingPathComponent("tesla-six-camera", isDirectory: true)
            let teslaRecent = teslaSixSource.appendingPathComponent("TeslaCam/RecentClips", isDirectory: true)
            let teslaSaved = teslaSixSource.appendingPathComponent("TeslaCam/SavedClips/2026-06-16_133900", isDirectory: true)
            let teslaSentry = teslaSixSource.appendingPathComponent("TeslaCam/SentryClips/2026-06-16_134400", isDirectory: true)
            for folder in [teslaRecent, teslaSaved, teslaSentry] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            for (folder, timestamp) in [
                (teslaRecent, "2026-06-16_133800"),
                (teslaSaved, "2026-06-16_133900"),
                (teslaSentry, "2026-06-16_134400")
            ] {
                for channel in ["front", "back", "left_repeater", "right_repeater", "left_pillar", "right_pillar"] {
                    try Data(repeating: 52, count: 1024).write(to: folder.appendingPathComponent("\(timestamp)-\(channel).mp4"))
                }
            }
            try "{}".data(using: .utf8)?.write(to: teslaSentry.appendingPathComponent("event.json"))
            try Data(repeating: 1, count: 32).write(to: teslaSentry.appendingPathComponent("thumb.png"))

            let teslaScan = try scanner.scan(sourceURL: teslaSixSource, profiles: profiles)
            let teslaChannels = Set(teslaScan.clips.filter { $0.sourceURL.pathExtension.lowercased() == "mp4" }.map(\.channel))
            guard teslaScan.selectedProfile?.id == "tesla-dashcam",
                  teslaScan.identifiedCamera?.manufacturer == "Tesla",
                  teslaScan.identifiedCamera?.model == "TeslaCam 6-Camera",
                  teslaChannels.isSuperset(of: ["front", "rear", "left_repeater", "right_repeater", "left_pillar", "right_pillar"]),
                  teslaScan.clips.contains(where: { $0.mode == "continuous" && $0.relativePath.contains("RecentClips") }),
                  teslaScan.clips.contains(where: { $0.mode == "driving_event" && $0.relativePath.contains("SavedClips") }),
                  teslaScan.clips.contains(where: { $0.mode.hasPrefix("parking") && $0.relativePath.contains("SentryClips") }),
                  teslaScan.diagnostics.contains(where: { $0.stage == "tesla_channel_configuration" && $0.outcome == "parsed_safe_fields" }) else {
                print("VERIFY FAIL: TeslaCam 6-camera scan should identify channel configuration safely: profile=\(teslaScan.selectedProfile?.id ?? "nil") identified=\(String(describing: teslaScan.identifiedCamera)) channels=\(teslaChannels) modes=\(teslaScan.clips.map { "\($0.relativePath):\($0.mode):\($0.channel)" }) diagnostics=\(teslaScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }

            let z4TimelapseSource = temp.appendingPathComponent("z4-timelapse", isDirectory: true)
            try FileManager.default.createDirectory(at: z4TimelapseSource.appendingPathComponent("VIDEO", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: z4TimelapseSource.appendingPathComponent("PROTECTED", isDirectory: true), withIntermediateDirectories: true)
            for suffix in ["L", "R", "B"] {
                try createSparseFile(
                    at: z4TimelapseSource.appendingPathComponent("VIDEO/20260609_130000_\(suffix).MP4"),
                    size: suffix == "B" ? 120_000_000 : 400_000_000
                )
            }
            for minute in 0..<4 {
                let timestamp = String(format: "20260609_130%d00", minute)
                for suffix in ["L", "R", "B"] {
                    try createSparseFile(
                        at: z4TimelapseSource.appendingPathComponent("PROTECTED/P\(timestamp)_\(suffix).MP4"),
                        size: suffix == "B" ? 120_000_000 : 400_000_000
                    )
                }
            }
            for suffix in ["L", "R", "B"] {
                try createSparseFile(
                    at: z4TimelapseSource.appendingPathComponent("PROTECTED/P20260609_140000_\(suffix).MP4"),
                    size: suffix == "B" ? 120_000_000 : 400_000_000
                )
            }
            let z4TimelapseScan = try scanner.scan(sourceURL: z4TimelapseSource, profiles: profiles)
            guard z4TimelapseScan.candidates.first?.profile.id == "cansonic-ultradash-z4-standard" else {
                print("VERIFY FAIL: Z4 timelapse fixture did not select Z4")
                return false
            }
            let z4PatternCounts = Dictionary(grouping: z4TimelapseScan.clips.compactMap(\.inferredParkingPattern), by: { $0 })
                .mapValues(\.count)
            guard z4PatternCounts[.timelapse] == 12,
                  z4PatternCounts[.motionOrImpact] == 3,
                  z4PatternCounts[.impactDetection] == nil else {
                print("VERIFY FAIL: Z4 protected P clips mislabeled: \(z4PatternCounts.map { "\($0.key.rawValue)=\($0.value)" }.sorted())")
                return false
            }

            let scan = try scanner.scanWithOSD(sourceURL: source, profiles: profiles)
            guard scan.candidates.first?.profile.id == "vantrue-e1-pro" else {
                print("VERIFY FAIL: E1 Pro was not top candidate")
                return false
            }
            guard scan.candidates.first?.confidence == .high else {
                print("VERIFY FAIL: E1 Pro did not score high confidence")
                return false
            }
            guard scan.diagnostics.contains(where: { $0.stage == "osd_ocr_gate" && $0.outcome == "skipped_no_ocr_competition" }) else {
                print("VERIFY FAIL: OSD gate diagnostic missing")
                return false
            }

            let a329sSource = temp.appendingPathComponent("A329S", isDirectory: true)
            try FileManager.default.createDirectory(at: a329sSource.appendingPathComponent("DCIM/Movie/Parking", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: a329sSource.appendingPathComponent("DCIM/Movie/RO", isDirectory: true), withIntermediateDirectories: true)
            try Data(repeating: 21, count: 1024).write(to: a329sSource.appendingPathComponent("DCIM/Movie/2026_0528_130000_000001F.MP4"))
            try Data(repeating: 22, count: 1024).write(to: a329sSource.appendingPathComponent("DCIM/Movie/2026_0528_130000_000001I.MP4"))
            try Data(repeating: 23, count: 1024).write(to: a329sSource.appendingPathComponent("DCIM/Movie/2026_0528_130000_000001R.MP4"))
            try Data(repeating: 24, count: 1024).write(to: a329sSource.appendingPathComponent("DCIM/Movie/Parking/2026_0528_131000_000002PF.MP4"))
            try Data(repeating: 25, count: 1024).write(to: a329sSource.appendingPathComponent("DCIM/Movie/Parking/2026_0528_131000_000002PI.MP4"))
            try Data(repeating: 26, count: 1024).write(to: a329sSource.appendingPathComponent("DCIM/Movie/Parking/2026_0528_131000_000002PR.MP4"))
            try Data(repeating: 27, count: 1024).write(to: a329sSource.appendingPathComponent("DCIM/Movie/RO/2026_0528_132000_000003PF.MP4"))

            let a329sScan = try scanner.scan(sourceURL: a329sSource, profiles: profiles)
            guard a329sScan.candidates.first?.profile.id == "viofo-a329s" else {
                print("VERIFY FAIL: A329S volume-label tie did not beat A229 Plus: \(a329sScan.candidates.prefix(3).map { "\($0.profile.id)=\($0.score)" })")
                return false
            }
            guard Set(a329sScan.clips.map(\.channel)) == ["front", "interior", "rear"] else {
                print("VERIFY FAIL: A329S parking channels leaked into physical channels: \(Set(a329sScan.clips.map(\.channel)).sorted())")
                return false
            }
            var a329sFilters = FilterState()
            a329sFilters.selectedModes = Set(a329sScan.clips.map(\.mode))
            a329sFilters.selectedChannels = Set(a329sScan.clips.map(\.channel))
            let a329sProfile = a329sScan.selectedProfile ?? .genericNewDashcam
            let allA329sPlan = CopyPlanner().makePlan(
                sourceRoot: a329sSource,
                destinationRoot: destination,
                profile: a329sProfile,
                clips: a329sScan.clips,
                filters: a329sFilters
            )
            guard allA329sPlan.items.count == 7 else {
                print("VERIFY FAIL: A329S plan should include all fixtures before filtering: \(allA329sPlan.items.count)")
                return false
            }
            a329sFilters.selectedModes = a329sFilters.selectedModes.filter { !ClipItem.isParkingMode($0) }
            let noParkingA329sPlan = CopyPlanner().makePlan(
                sourceRoot: a329sSource,
                destinationRoot: destination,
                profile: a329sProfile,
                clips: a329sScan.clips,
                filters: a329sFilters
            )
            guard noParkingA329sPlan.items.count == 3,
                  noParkingA329sPlan.items.allSatisfy({ !$0.clip.isParkingFootage }) else {
                print("VERIFY FAIL: deselecting parking did not remove all A329S parking footage: \(noParkingA329sPlan.items.map { $0.clip.relativePath })")
                return false
            }

            let a329tSource = temp.appendingPathComponent("UNLABELED-CARD", isDirectory: true)
            try FileManager.default.createDirectory(at: a329tSource.appendingPathComponent("DCIM/Movie/Parking", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: a329tSource.appendingPathComponent("DCIM/Movie/RO", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: a329tSource.appendingPathComponent("DCIM/Photo", isDirectory: true), withIntermediateDirectories: true)
            for index in 1...30 {
                let sequence = String(format: "%06d", 314000 + index)
                let second = String(format: "%02d", index % 60)
                for suffix in ["F", "R", "T"] {
                    try Data(repeating: UInt8(index), count: 1024).write(
                        to: a329tSource.appendingPathComponent("DCIM/Movie/2026_0609_1022\(second)_\(sequence)\(suffix).MP4")
                    )
                }
                for suffix in ["PF", "PR", "PT"] {
                    try Data(repeating: UInt8(index), count: 512).write(
                        to: a329tSource.appendingPathComponent("DCIM/Movie/Parking/2026_0609_1122\(second)_\(sequence)\(suffix).MP4")
                    )
                    try Data(repeating: UInt8(index), count: 256).write(
                        to: a329tSource.appendingPathComponent("DCIM/Movie/RO/2026_0609_1222\(second)_\(sequence)\(suffix).MP4")
                    )
                }
                for suffix in ["F", "R", "T", "PF", "PR", "PT"] {
                    try Data(repeating: UInt8(index), count: 128).write(
                        to: a329tSource.appendingPathComponent("DCIM/Photo/2026_0609_1322\(second)_\(sequence)\(suffix).JPG")
                    )
                }
            }

            let a329tScan = try scanner.scan(sourceURL: a329tSource, profiles: profiles)
            guard a329tScan.candidates.first?.profile.id == "viofo-a329t" else {
                print("VERIFY FAIL: A329T-specific T/PT evidence did not beat A229 siblings: \(a329tScan.candidates.prefix(4).map { "\($0.profile.id)=\($0.score):\($0.evidence.joined(separator: "|"))" })")
                return false
            }
            guard a329tScan.selectedProfile?.id == "viofo-a329t" else {
                print("VERIFY FAIL: A329T fixture selected \(a329tScan.selectedProfile?.id ?? "nil"); candidates \(a329tScan.candidates.prefix(6).map { "\($0.profile.id)=\($0.score):\($0.evidence.joined(separator: "|"))" }); diagnostics \(a329tScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }
            guard Set(a329tScan.clips.map(\.channel)) == ["front", "rear", "telephoto"],
                  a329tScan.clips.filter({ $0.filename.hasSuffix("T.MP4") || $0.filename.hasSuffix("T.JPG") }).allSatisfy({ $0.channel == "telephoto" }),
                  a329tScan.clips.filter({ $0.relativePath.contains("/RO/") && $0.isVideo }).allSatisfy({ $0.mode == "parking_impact_detection" }),
                  !a329tScan.clips.contains(where: { $0.mode == "parking_continuous_low_bitrate" }) else {
                print("VERIFY FAIL: A329T channels or parking subtype: \(Set(a329tScan.clips.map(\.channel)).sorted())")
                return false
            }

            // Exercise the filename-sampling path used for cards with >2,000 files.
            let largeA329tSource = temp.appendingPathComponent("UNLABELED-LARGE-CARD", isDirectory: true)
            try FileManager.default.createDirectory(at: largeA329tSource.appendingPathComponent("DCIM/Movie/Parking"), withIntermediateDirectories: true)
            for index in 1...700 {
                for suffix in ["F", "R", "T"] {
                    try Data([UInt8(index % 256)]).write(to: largeA329tSource.appendingPathComponent(
                        String(format: "DCIM/Movie/2026_0609_%02d%02d%02d_%06d%@.MP4", 10, index / 60, index % 60, index, suffix)
                    ))
                }
            }
            for suffix in ["PF", "PR", "PT"] {
                try Data([1]).write(to: largeA329tSource.appendingPathComponent("DCIM/Movie/Parking/2026_0609_120000_900001\(suffix).MP4"))
            }
            let largeA329tScan = try scanner.scan(sourceURL: largeA329tSource, profiles: profiles)
            guard largeA329tScan.selectedProfile?.id == "viofo-a329t",
                  Set(largeA329tScan.clips.map(\.channel)) == ["front", "rear", "telephoto"],
                  largeA329tScan.clips.filter({ $0.filename.hasSuffix("T.MP4") }).allSatisfy({ $0.channel == "telephoto" }) else {
                print("VERIFY FAIL: large A329T card selected \(largeA329tScan.selectedProfile?.id ?? "nil") with channels \(Set(largeA329tScan.clips.map(\.channel)).sorted())")
                return false
            }

            // User-provided examples support F/R/I/T; the sanitized submission
            // itself has no names. Parking suffixes and folder paths remain inferred.
            let t340Source = temp.appendingPathComponent("UNLABELED-T340-CARD", isDirectory: true)
            try FileManager.default.createDirectory(at: t340Source.appendingPathComponent("DCIM/Movie/Parking"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: t340Source.appendingPathComponent("DCIM/Movie/RO"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: t340Source.appendingPathComponent("DCIM/Photo"), withIntermediateDirectories: true)
            for index in 1...12 {
                let sequence = String(format: "%06d", 414000 + index)
                let second = String(format: "%02d", index)
                for suffix in ["F", "R", "I", "T"] {
                    try Data([UInt8(index)]).write(to: t340Source.appendingPathComponent(
                        "DCIM/Movie/2026_0609_1022\(second)_\(sequence)\(suffix).MP4"
                    ))
                }
                for suffix in ["PF", "PR", "PI", "PT"] {
                    try Data([UInt8(index)]).write(to: t340Source.appendingPathComponent(
                        "DCIM/Movie/Parking/2026_0609_1122\(second)_\(sequence)\(suffix).MP4"
                    ))
                    try Data([UInt8(index)]).write(to: t340Source.appendingPathComponent(
                        "DCIM/Movie/RO/2026_0609_1222\(second)_\(sequence)\(suffix).MP4"
                    ))
                    try Data([UInt8(index)]).write(to: t340Source.appendingPathComponent(
                        "DCIM/Photo/2026_0609_1322\(second)_\(sequence)\(suffix).JPG"
                    ))
                }
            }
            let ownerExampleNames = [
                "2026_0930_121758_000266T.MP4": "telephoto",
                "2026_0930_121758_000267I.MP4": "interior",
                "2026_0930_121758_000268R.MP4": "rear",
                "2026_0930_121758_000269F.MP4": "front",
                "2026_1001_005952_000001F.MP4": "front",
                "2026_1001_005952_000002T.MP4": "telephoto",
                "2026_1001_005952_000003I.MP4": "interior",
                "2026_1001_005952_000004R.MP4": "rear"
            ]
            for name in ownerExampleNames.keys {
                try Data([1]).write(to: t340Source.appendingPathComponent("DCIM/Movie/\(name)"))
            }
            let t340Scan = try scanner.scan(sourceURL: t340Source, profiles: profiles)
            let lockedURL = t340Source.appendingPathComponent("DCIM/Movie/RO/2026_0609_122201_414001PF.MP4")
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: lockedURL.path)
            let t340Learning = MainActor.assumeIsolated { () -> FeedbackScanSnapshot? in
                let model = TransferViewModel()
                model.profiles = profiles
                model.loadScanResultForVerification(source: MountedSource(url: t340Source, name: "Private Card"), scanResult: t340Scan)
                let completed = model.makeFeedbackScanSnapshot()
                // A rescanning sheet must not reuse a previously valid preview.
                model.isScanning = true
                guard model.makeFeedbackScanSnapshot() == nil else { return nil }
                model.submitFeedback(kind: .training, message: "Test", contact: "", includeScan: true,
                                     scanSnapshot: completed, scanRevisionAtPreview: model.scanRevision,
                                     training: CardTrainingDetails(manufacturer: "VIOFO", model: "T340", channelSetup: "4CH", notes: ""))
                guard model.feedbackMessage.contains("incomplete"), !model.isSubmittingFeedback else { return nil }
                model.isScanning = false
                // Completed structural evidence remains useful without fabricated measurements.
                guard completed?.evidenceCounts?.retainedMeasurements == 0 else { return nil }
                return completed
            }
            guard let t340Learning,
                  t340Learning.directorySummaries.contains(where: { $0.path == "DCIM/Movie/RO" }),
                  let locked = t340Learning.mediaFileSamples.first(where: { $0.filename == lockedURL.lastPathComponent }),
                  locked.folder == "DCIM/Movie/RO", locked.filesystemReadOnly == true,
                  locked.permissionBits == 0o444, locked.channel == "front",
                  t340Learning.mediaFileSamples.contains(where: { $0.folder == "DCIM/Movie/Parking" }),
                  t340Learning.mediaFileSamples.count <= 120,
                  !String(decoding: try JSONEncoder().encode(t340Learning), as: UTF8.self).contains(t340Source.path),
                  (try FileManager.default.attributesOfItem(atPath: lockedURL.path)[.posixPermissions] as? NSNumber)?.intValue == 0o444 else {
                print("VERIFY FAIL: card-learning folder/file linkage, read-only evidence or source immutability")
                return false
            }
            var learningPaths = CardLearningPaths()
            guard learningPaths.folder("DCIM/Movie/RO") == "DCIM/Movie/RO",
                  learningPaths.folder("Family Trip/Movie") == "folder-1/Movie",
                  learningPaths.folder("Family Trip/Photo") == "folder-1/Photo",
                  learningPaths.folder("Other Trip/Movie") == "folder-2/Movie",
                  learningPaths.folder("../DCIM") == nil,
                  CardLearningPaths.acceptedFolder("Family Trip/Movie") == nil,
                  CardLearningPaths.acceptedFolder("/DCIM/Movie") == nil else {
                print("VERIFY FAIL: structural learning leaked private folder names or collapsed distinct directories")
                return false
            }
            guard ownerExampleNames.allSatisfy({ name, channel in
                t340Scan.clips.contains { $0.filename == name && $0.channel == channel }
            }) else {
                print("VERIFY FAIL: owner-provided T340 filename channels")
                return false
            }
            guard t340Scan.selectedProfile?.id == "viofo-t340",
                  Set(t340Scan.clips.map(\.channel)) == ["front", "rear", "interior", "telephoto"],
                  t340Scan.clips.filter({ $0.filename.hasSuffix("T.MP4") || $0.filename.hasSuffix("T.JPG") }).allSatisfy({ $0.channel == "telephoto" }),
                  t340Scan.clips.filter({ $0.relativePath.contains("/RO/") && $0.isVideo }).allSatisfy({ $0.mode == "parking_impact_detection" }),
                  !t340Scan.clips.contains(where: { $0.mode == "parking_continuous_low_bitrate" }) else {
                print("VERIFY FAIL: T340 4CH profile, channels, or parking subtype: \(t340Scan.selectedProfile?.id ?? "nil"), \(Set(t340Scan.clips.map(\.channel)).sorted()), \(t340Scan.candidates.prefix(4).map { "\($0.profile.id)=\($0.score)" })")
                return false
            }
            var t340Filters = FilterState()
            t340Filters.selectedModes = Set(t340Scan.clips.map(\.mode))
            t340Filters.selectedChannels = Set(t340Scan.clips.map(\.channel))
            let t340Plan = CopyPlanner().makePlan(
                sourceRoot: t340Source,
                destinationRoot: destination,
                profile: t340Scan.selectedProfile!,
                clips: t340Scan.clips,
                filters: t340Filters
            )
            guard t340Plan.items.count == t340Scan.clips.filter({ $0.excludedReason == nil && $0.isVideo }).count,
                  Set(t340Plan.items.map(\.clip.channel)) == ["front", "rear", "interior", "telephoto"] else {
                print("VERIFY FAIL: T340 four-channel transfer plan omitted recordings")
                return false
            }
            let largeT340Source = temp.appendingPathComponent("UNLABELED-LARGE-T340-CARD", isDirectory: true)
            try FileManager.default.createDirectory(at: largeT340Source.appendingPathComponent("DCIM/Movie"), withIntermediateDirectories: true)
            for index in 1...550 {
                for suffix in ["F", "R", "I", "T"] {
                    try Data([UInt8(index % 256)]).write(to: largeT340Source.appendingPathComponent(
                        String(format: "DCIM/Movie/2026_0609_%02d%02d%02d_%06d%@.MP4", 10, index / 60, index % 60, index, suffix)
                    ))
                }
            }
            let largeT340Scan = try scanner.scan(sourceURL: largeT340Source, profiles: profiles)
            guard largeT340Scan.selectedProfile?.id == "viofo-t340",
                  Set(largeT340Scan.clips.map(\.channel)) == ["front", "rear", "interior", "telephoto"] else {
                print("VERIFY FAIL: large T340 4CH card selected \(largeT340Scan.selectedProfile?.id ?? "nil") with channels \(Set(largeT340Scan.clips.map(\.channel)).sorted())")
                return false
            }

            let cansonicZ4Source = temp.appendingPathComponent("ULTRADASH", isDirectory: true)
            try FileManager.default.createDirectory(at: cansonicZ4Source.appendingPathComponent("VIDEO", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: cansonicZ4Source.appendingPathComponent("PROTECTED", isDirectory: true), withIntermediateDirectories: true)
            for suffix in ["L", "R", "B"] {
                try Data(repeating: 41, count: 1024).write(
                    to: cansonicZ4Source.appendingPathComponent("VIDEO/20260609_114113_\(suffix).MP4")
                )
                try Data(repeating: 42, count: 1024).write(
                    to: cansonicZ4Source.appendingPathComponent("PROTECTED/P20260609_114525_\(suffix).MP4")
                )
            }

            let cansonicZ4Scan = try scanner.scan(sourceURL: cansonicZ4Source, profiles: profiles)
            guard cansonicZ4Scan.selectedProfile?.id == "cansonic-ultradash-z4-standard" else {
                print("VERIFY FAIL: Cansonic Z4 selected \(cansonicZ4Scan.selectedProfile?.id ?? "nil"); candidates \(cansonicZ4Scan.candidates.prefix(3).map { "\($0.profile.id)=\($0.score):\($0.evidence.joined(separator: "|"))" })")
                return false
            }
            guard !cansonicZ4Scan.candidates.contains(where: { $0.profile.id == "cansonic-ultradash-z3plus-standard" }) else {
                print("VERIFY FAIL: Cansonic Z3+ should be disqualified by Z4 VIDEO/PROTECTED card layout")
                return false
            }
            let cansonicCategories = Dictionary(grouping: cansonicZ4Scan.clips, by: \.outputCategory).mapValues(\.count)
            guard cansonicCategories["Driving"] == 3,
                  cansonicCategories["Parking Events"] == 3 else {
                print("VERIFY FAIL: Cansonic Z4 output groups wrong: \(cansonicCategories)")
                return false
            }
            guard Set(cansonicZ4Scan.clips.map(\.displayMode)).contains("Parking Motion / Impact") else {
                print("VERIFY FAIL: Cansonic Z4 protected clips were not labeled as parking motion/impact")
                return false
            }
            guard Set(cansonicZ4Scan.clips.map(\.channel)) == ["front", "front_telephoto", "rear"] else {
                print("VERIFY FAIL: Cansonic Z4 channels wrong: \(Set(cansonicZ4Scan.clips.map(\.channel)).sorted())")
                return false
            }

            var filters = FilterState()
            filters.selectedModes = Set(scan.clips.map(\.mode))
            filters.selectedChannels = Set(scan.clips.map(\.channel))

            guard let profile = scan.selectedProfile else {
                print("VERIFY FAIL: selected profile missing")
                return false
            }

            let selectableVideoClips = scan.clips.filter { $0.excludedReason == nil && $0.isVideo }
            guard selectableVideoClips.allSatisfy({ filters.selectedModes.contains($0.mode) && filters.selectedChannels.contains($0.channel) }) else {
                print("VERIFY FAIL: some downloadable videos are not represented by recording type/channel selections")
                return false
            }

            let plan = CopyPlanner().makePlan(
                sourceRoot: source,
                destinationRoot: destination,
                profile: profile,
                clips: scan.clips,
                filters: filters,
                namingOptions: OutputNamingOptions(videoFilenameSuffix: "Opp traffic up Maltby cloudy")
            )

            guard plan.items.count == 2, plan.selectedBytes == 3072 else {
                print("VERIFY FAIL: unexpected plan \(plan.items.count) files \(plan.selectedBytes) bytes")
                return false
            }
            guard Set(plan.items.map(\.clip.id)) == Set(selectableVideoClips.map(\.id)) else {
                print("VERIFY FAIL: fully selected recording type/channel filters did not plan exactly all downloadable videos")
                return false
            }
            guard let firstQueueItem = plan.items.first else {
                print("VERIFY FAIL: copy plan had no selectable queue item")
                return false
            }
            let selectedRunPlan = plan.limitedToMediaItemIDs([firstQueueItem.id])
            guard selectedRunPlan.items.map(\.id) == [firstQueueItem.id],
                  selectedRunPlan.selectedFileCount == 1,
                  selectedRunPlan.selectedBytes == firstQueueItem.clip.size else {
                print("VERIFY FAIL: selected queue rows did not limit the run plan")
                return false
            }
            var emptyModeFilters = filters
            emptyModeFilters.selectedModes = []
            let emptyModePlan = CopyPlanner().makePlan(
                sourceRoot: source,
                destinationRoot: destination,
                profile: profile,
                clips: scan.clips,
                filters: emptyModeFilters
            )
            guard emptyModePlan.items.isEmpty else {
                print("VERIFY FAIL: deselecting all recording types should clear the download queue")
                return false
            }
            var emptyChannelFilters = filters
            emptyChannelFilters.selectedChannels = []
            let emptyChannelPlan = CopyPlanner().makePlan(
                sourceRoot: source,
                destinationRoot: destination,
                profile: profile,
                clips: scan.clips,
                filters: emptyChannelFilters
            )
            guard emptyChannelPlan.items.isEmpty else {
                print("VERIFY FAIL: deselecting all channels should clear the download queue")
                return false
            }
            guard plan.items.contains(where: { $0.destinationURL.lastPathComponent == "20260101_120000_00001_N_A Opp traffic up Maltby cloudy.MP4" }) else {
                print("VERIFY FAIL: video filename suffix was not inserted before the extension")
                return false
            }
            guard !plan.items.contains(where: { $0.destinationURL.lastPathComponent.hasSuffix(".MP4 Opp traffic up Maltby cloudy") }) else {
                print("VERIFY FAIL: video filename suffix changed the extension")
                return false
            }
            guard plan.supportItems.isEmpty else {
                print("VERIFY FAIL: settings files were included by default")
                return false
            }
            guard !plan.items.contains(where: { $0.destinationURL.path.contains(profile.displayName) }) else {
                print("VERIFY FAIL: plan still creates a model-name folder by default")
                return false
            }
            guard !plan.items.contains(where: { $0.destinationURL.path.contains("/2026-01-01/") || $0.destinationURL.path.contains("/front/") || $0.destinationURL.path.contains("/rear/") }) else {
                print("VERIFY FAIL: plan still creates date or channel folders by default")
                return false
            }
            guard plan.items.contains(where: { $0.destinationURL.path.contains("/Driving/") }) else {
                print("VERIFY FAIL: driving output folder missing")
                return false
            }
            guard plan.items.contains(where: { $0.destinationURL.path.contains("/Parking/") || $0.destinationURL.path.contains("/Parking Events/") }) else {
                print("VERIFY FAIL: parking output folder missing")
                return false
            }
            var oneFolderFilters = filters
            oneFolderFilters.outputOrganizationMode = .oneFolder
            let oneFolderPlan = CopyPlanner().makePlan(
                sourceRoot: source,
                destinationRoot: destination,
                profile: profile,
                clips: scan.clips,
                filters: oneFolderFilters
            )
            guard oneFolderPlan.items.allSatisfy({ $0.destinationURL.deletingLastPathComponent().standardizedFileURL == destination.standardizedFileURL }) else {
                print("VERIFY FAIL: one-folder organization should copy media directly to the download folder")
                return false
            }
            var dateFolderFilters = filters
            dateFolderFilters.outputOrganizationMode = .byDate
            let dateFolderPlan = CopyPlanner().makePlan(
                sourceRoot: source,
                destinationRoot: destination,
                profile: profile,
                clips: scan.clips,
                filters: dateFolderFilters
            )
            guard dateFolderPlan.items.allSatisfy({ $0.destinationURL.path.contains("/2026-01-01/") }) else {
                print("VERIFY FAIL: date organization should use clip timestamp folders")
                return false
            }
            var cameraFolderFilters = filters
            cameraFolderFilters.outputOrganizationMode = .byCamera
            let cameraFolderPlan = CopyPlanner().makePlan(
                sourceRoot: source,
                destinationRoot: destination,
                profile: profile,
                clips: scan.clips,
                filters: cameraFolderFilters
            )
            guard cameraFolderPlan.items.allSatisfy({ $0.destinationURL.path.contains("/Vantrue E1 Pro/") }) else {
                print("VERIFY FAIL: camera organization should use the detected camera folder")
                return false
            }

            filters.includeCameraSettings = true
            let settingsPlan = CopyPlanner().makePlan(
                sourceRoot: source,
                destinationRoot: destination,
                profile: profile,
                clips: scan.clips,
                filters: filters
            )
            guard settingsPlan.supportItems.contains(where: { $0.relativePath == "Config/settings.ini" }) else {
                print("VERIFY FAIL: Config settings file was not planned")
                return false
            }
            let sensitiveSupportPaths = Set(settingsPlan.supportItems.map(\.relativePath))
            guard !sensitiveSupportPaths.contains("Config/bt_ssid.bin"),
                  !sensitiveSupportPaths.contains("Config/wifi_password.ini"),
                  !sensitiveSupportPaths.contains("SETTING/device.uid"),
                  !sensitiveSupportPaths.contains("Config/helper.exe") else {
                print("VERIFY FAIL: sensitive/private support files were planned: \(sensitiveSupportPaths.sorted())")
                return false
            }
            guard settingsPlan.supportItems.first?.destinationURL.path.contains("/Camera Settings/") == true else {
                print("VERIFY FAIL: settings file destination folder missing")
                return false
            }

            // Synthetic H1 fixture based on historical layout, not private media or filenames.
            let h1Aliases = ["H1", "H1 QHD", "H1QHD", "H1-QHD", "H1-QHD-INFINITE", "H1 QHD Infinite"]
            guard h1Aliases.allSatisfy({
                KnownDashcamCatalog.exactModelMatch(manufacturer: "Vueroid", modelText: $0)?.model == "H1 QHD Infinite"
            }),
                  KnownDashcamCatalog.exactModelMention("model=H1-QHD-INFINITE V0.5.9", manufacturer: "Vueroid")?.model == "H1 QHD Infinite" else {
                print("VERIFY FAIL: H1 public aliases did not resolve to the canonical model")
                return false
            }
            let h1SelectorOK = MainActor.assumeIsolated { () -> Bool in
                let viewModel = TransferViewModel()
                viewModel.profiles = profiles
                let choices = viewModel.cameraModelsByBrand.first { $0.brand == "Vueroid" }?.models ?? []
                let h1Choices = choices.filter { $0.model == "H1 QHD Infinite" }
                let supportedChoiceOK = h1Choices.count == 1 && h1Choices.first?.profile?.id == "vueroid-h1"
                    && h1Choices.first?.isCatalogOnly == false
                    && !choices.contains(where: { $0.model == "H1" })
                viewModel.profiles = []
                let catalogChoice = viewModel.cameraModelsByBrand.first { $0.brand == "Vueroid" }?
                    .models.first { $0.model == "H1 QHD Infinite" }
                return supportedChoiceOK && catalogChoice?.isCatalogOnly == true
            }
            guard h1SelectorOK else {
                print("VERIFY FAIL: H1 public selector missing, duplicated, or catalog-only")
                return false
            }
            let h1Source = temp.appendingPathComponent("synthetic-h1-card", isDirectory: true)
            for folder in ["CONFIG", "INF", "EVENT", "PARK", "PEVENT", "USER"] {
                try FileManager.default.createDirectory(at: h1Source.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            try Data("H1-QHD-INFINITE V0.5.9\u{0}H1-QHD-INFINITE".utf8).write(to: h1Source.appendingPathComponent("CONFIG/config.bin"))
            try Data("Synthetic boot evidence: 1CH; DRIVE TO PARK".utf8).write(to: h1Source.appendingPathComponent("CONFIG/.boot.log"))
            for (folder, token) in [("INF", "INF"), ("EVENT", "EVT"), ("PARK", "PRK"), ("PEVENT", "PVT"), ("USER", "USR")] {
                try Data(repeating: 31, count: 1024).write(to: h1Source.appendingPathComponent("\(folder)/20000101_120000_\(token)_N.mp4"))
            }
            let h1Scan = try scanner.scan(sourceURL: h1Source, profiles: profiles)
            let h1Clips = h1Scan.clips.filter { $0.excludedReason == nil }
            let h1Categories = Dictionary(grouping: h1Clips, by: \.outputCategory).mapValues(\.count)
            guard h1Scan.selectedProfile?.id == "vueroid-h1",
                  h1Scan.candidates.first?.confidence == .high,
                  h1Scan.identifiedCamera?.model == "H1 QHD Infinite",
                  h1Scan.identifiedCamera?.isSupported == true,
                  !h1Scan.candidates.contains(where: { $0.profile.id.hasPrefix("vueroid-s1-") }),
                  h1Clips.count == 5,
                  Set(h1Clips.map(\.channel)) == ["front"],
                  h1Categories == ["Driving": 1, "Protected": 1, "Parking": 1, "Parking Events": 1, "Other": 1],
                  h1Clips.contains(where: { $0.mode == "parking" }) else {
                print("VERIFY FAIL: synthetic H1 exact identity, channels, categories, or unknown parking subtype changed")
                return false
            }
            // 1CH and shared folders cannot establish H1 identity without its exact marker.
            try FileManager.default.removeItem(at: h1Source.appendingPathComponent("CONFIG/config.bin"))
            let h1WithoutMarker = try scanner.scan(sourceURL: h1Source, profiles: profiles)
            guard h1WithoutMarker.selectedProfile?.id == "generic-new-dashcam" else {
                print("VERIFY FAIL: shared Vueroid structure or 1CH incorrectly selected an exact model")
                return false
            }
            print("VERIFY PASS: synthetic H1 public selector, aliases, exact identity, front-only categories, and unknown parking subtype")

            let vueroidSource = temp.appendingPathComponent("vueroid-s1", isDirectory: true)
            try FileManager.default.createDirectory(at: vueroidSource.appendingPathComponent("CONFIG", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: vueroidSource.appendingPathComponent("INF", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: vueroidSource.appendingPathComponent("PARK", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: vueroidSource.appendingPathComponent("PEVENT", isDirectory: true), withIntermediateDirectories: true)
            try Data("S1-4K-INFINITE V1.5.5\u{0}S1-4K-INFINITE".utf8).write(to: vueroidSource.appendingPathComponent("CONFIG/config.bin"))
            try Data(repeating: 3, count: 1024).write(to: vueroidSource.appendingPathComponent("INF/20260101_120000_INF_F_N.mp4"))
            try Data(repeating: 4, count: 1024).write(to: vueroidSource.appendingPathComponent("PARK/20260101_121000_PRK_F_N.mp4"))
            try Data(repeating: 5, count: 1024).write(to: vueroidSource.appendingPathComponent("PEVENT/20260101_122000_PVT_F_N.mp4"))
            try Data("boot ok".utf8).write(to: vueroidSource.appendingPathComponent(".boot.log"))

            let vueroidScan = try scanner.scan(sourceURL: vueroidSource, profiles: profiles)
            guard vueroidScan.candidates.first?.profile.id == "vueroid-s1-4k-infinite",
                  !vueroidScan.candidates.contains(where: { $0.profile.id == "vueroid-h1" }) else {
                print("VERIFY FAIL: Vueroid S1 was not top candidate")
                return false
            }
            guard vueroidScan.identifiedCamera?.manufacturer == "Vueroid",
                  vueroidScan.identifiedCamera?.model == "S1 4K Infinite",
                  vueroidScan.identifiedCamera?.isSupported == true,
                  vueroidScan.diagnostics.contains(where: {
                      $0.stage == "safe_model_metadata" &&
                          $0.detail.contains("CONFIG/config.bin") &&
                          $0.detail.contains("S1 4K Infinite")
                  }) else {
                print("VERIFY FAIL: Vueroid S1 safe metadata did not identify supported profile: identified=\(String(describing: vueroidScan.identifiedCamera)), diagnostics=\(vueroidScan.diagnostics.map { "\($0.stage):\($0.outcome):\($0.detail)" })")
                return false
            }

            let vueroidQHDSource = temp.appendingPathComponent("vueroid-s1-qhd", isDirectory: true)
            try FileManager.default.createDirectory(at: vueroidQHDSource.appendingPathComponent("CONFIG", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: vueroidQHDSource.appendingPathComponent("INF", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: vueroidQHDSource.appendingPathComponent("PEVENT", isDirectory: true), withIntermediateDirectories: true)
            try Data("S1-QHD-INFINITE V1.0.4\u{0}S1-QHD-INFINITE".utf8).write(to: vueroidQHDSource.appendingPathComponent("CONFIG/config.bin"))
            for channel in ["F", "I", "R"] {
                try Data(repeating: 12, count: 1024).write(
                    to: vueroidQHDSource.appendingPathComponent("INF/20260908_100000_INF_" + channel + "_N.mp4")
                )
                try Data(repeating: 13, count: 1024).write(
                    to: vueroidQHDSource.appendingPathComponent("PEVENT/20260908_101000_PVT_" + channel + "_N.mp4")
                )
            }

            let vueroidQHDScan = try scanner.scan(sourceURL: vueroidQHDSource, profiles: profiles)
            guard vueroidQHDScan.selectedProfile?.id == "vueroid-s1-qhd-infinite",
                  !vueroidQHDScan.candidates.contains(where: { $0.profile.id == "vueroid-h1" }),
                  vueroidQHDScan.identifiedCamera?.model == "S1 QHD Infinite",
                  vueroidQHDScan.identifiedCamera?.isSupported == true,
                  Set(vueroidQHDScan.clips.map(\.channel)) == Set(["front", "interior", "rear"]),
                  vueroidQHDScan.clips.filter({ $0.outputCategory == "Parking Events" }).count == 3 else {
                print("VERIFY FAIL: S1 QHD Infinite 3CH training profile was not selected or classified correctly: profile=" + (vueroidQHDScan.selectedProfile?.id ?? "nil") + ", identified=" + String(describing: vueroidQHDScan.identifiedCamera) + ", channels=" + String(describing: Set(vueroidQHDScan.clips.map(\.channel))))
                return false
            }

            let mixedArchiveSource = temp.appendingPathComponent("mixed-submission-archive", isDirectory: true)
            let nestedVueroidSource = mixedArchiveSource.appendingPathComponent("S1-4K", isDirectory: true)
            try FileManager.default.createDirectory(at: nestedVueroidSource.appendingPathComponent("CONFIG", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: nestedVueroidSource.appendingPathComponent("INF", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: nestedVueroidSource.appendingPathComponent("PARK", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: nestedVueroidSource.appendingPathComponent("PEVENT", isDirectory: true), withIntermediateDirectories: true)
            try Data("S1-4K-INFINITE V1.5.5\u{0}S1-4K-INFINITE".utf8).write(to: nestedVueroidSource.appendingPathComponent("CONFIG/config.bin"))
            try Data(repeating: 6, count: 1024).write(to: nestedVueroidSource.appendingPathComponent("INF/20260101_123000_INF_F_N.mp4"))
            try Data(repeating: 7, count: 1024).write(to: nestedVueroidSource.appendingPathComponent("PARK/20260101_124000_PRK_F_N.mp4"))
            try Data(repeating: 8, count: 1024).write(to: nestedVueroidSource.appendingPathComponent("PEVENT/20260101_125000_PVT_F_N.mp4"))

            try FileManager.default.createDirectory(
                at: mixedArchiveSource.appendingPathComponent("A329S/DCIM/Movie", isDirectory: true),
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: mixedArchiveSource.appendingPathComponent("comparison-images", isDirectory: true),
                withIntermediateDirectories: true
            )
            try Data(repeating: 9, count: 1024).write(to: mixedArchiveSource.appendingPathComponent("A329S/DCIM/Movie/20260101_130000_F.MP4"))
            try Data(repeating: 10, count: 512).write(to: mixedArchiveSource.appendingPathComponent("comparison-images/frame.jpg"))
            try Data(repeating: 11, count: 512).write(to: mixedArchiveSource.appendingPathComponent("project.psd"))

            let nestedVueroidScan = try scanner.scan(sourceURL: mixedArchiveSource, profiles: profiles)
            guard nestedVueroidScan.sourceURL.lastPathComponent == "S1-4K",
                  nestedVueroidScan.candidates.first?.profile.id == "vueroid-s1-4k-infinite",
                  nestedVueroidScan.identifiedCamera?.manufacturer == "Vueroid",
                  nestedVueroidScan.identifiedCamera?.model == "S1 4K Infinite",
                  nestedVueroidScan.identifiedCamera?.isSupported == true else {
                print("VERIFY FAIL: mixed archive did not resolve nested Vueroid card root: source=\(nestedVueroidScan.sourceURL.path), top=\(String(describing: nestedVueroidScan.candidates.first?.profile.id)), identified=\(String(describing: nestedVueroidScan.identifiedCamera))")
                return false
            }
            guard nestedVueroidScan.diagnostics.contains(where: {
                $0.stage == "source_root_resolution" &&
                    $0.outcome == "using_nested_card_root" &&
                    $0.detail.contains("S1-4K")
            }) else {
                print("VERIFY FAIL: nested Vueroid scan did not record source root resolution")
                return false
            }

            let explicitlyScopedScan = try scanner.scan(
                sourceURL: mixedArchiveSource,
                profiles: profiles,
                allowNestedCardRootDiscovery: false
            )
            guard explicitlyScopedScan.sourceURL.standardizedFileURL == mixedArchiveSource.standardizedFileURL,
                  explicitlyScopedScan.clips.contains(where: { $0.sourceURL.path.contains("S1-4K/") }),
                  explicitlyScopedScan.clips.contains(where: { $0.sourceURL.path.contains("A329S/") }) else {
                print("VERIFY FAIL: explicit source scope changed to a nested camera root")
                return false
            }
            let nestedVueroidLearningSnapshot = MainActor.assumeIsolated { () -> FeedbackScanSnapshot? in
                let viewModel = TransferViewModel()
                viewModel.profiles = profiles
                viewModel.loadScanResultForVerification(
                    source: MountedSource(url: mixedArchiveSource, name: "4TB SSD"),
                    scanResult: nestedVueroidScan
                )
                return viewModel.makeFeedbackScanSnapshot()
            }
            guard let nestedVueroidLearningSnapshot,
                  nestedVueroidLearningSnapshot.selectedProfileID == "vueroid-s1-4k-infinite",
                  nestedVueroidLearningSnapshot.effectiveSourceName == nil,
                  nestedVueroidLearningSnapshot.effectiveSourceRelativePath == nil,
                  !nestedVueroidLearningSnapshot.directorySummaries.isEmpty,
                  nestedVueroidLearningSnapshot.directorySummaries.allSatisfy({ CardLearningPaths.acceptedFolder($0.path) != nil }),
                  nestedVueroidLearningSnapshot.sampleRelativePaths.isEmpty else {
                print("VERIFY FAIL: nested Vueroid learning snapshot retained a source identifier or path")
                return false
            }

            let unknownVueroidSource = temp.appendingPathComponent("unknown-vueroid-family", isDirectory: true)
            for folder in ["EVENT", "INF", "PARK", "PEVENT", "USER"] {
                try FileManager.default.createDirectory(
                    at: unknownVueroidSource.appendingPathComponent(folder, isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            try Data(repeating: 41, count: 1024).write(to: unknownVueroidSource.appendingPathComponent("INF/20260101-120000-INF-N.mp4"))
            try Data(repeating: 42, count: 1024).write(to: unknownVueroidSource.appendingPathComponent("PARK/20260101-121000-PRK-N.mp4"))
            try Data(repeating: 43, count: 1024).write(to: unknownVueroidSource.appendingPathComponent("PEVENT/20260101-122000-PVT-N.mp4"))

            let unknownVueroidScan = try scanner.scan(sourceURL: unknownVueroidSource, profiles: profiles)
            guard unknownVueroidScan.selectedProfile?.id == "generic-new-dashcam" else {
                print("VERIFY FAIL: unknown Vueroid-style card should use generic fallback, got \(unknownVueroidScan.selectedProfile?.id ?? "nil")")
                return false
            }
            guard unknownVueroidScan.diagnostics.contains(where: { $0.stage == "profile_selection_guard" && $0.outcome == "selected_generic_new_card" }) else {
                print("VERIFY FAIL: unknown Vueroid-style card did not record profile selection guard")
                return false
            }

            let modes = Set(vueroidScan.clips.map(\.mode))
            guard modes.contains("parking"), modes.contains("parking_impact_detection") else {
                print("VERIFY FAIL: Vueroid parking modes not split: \(modes.sorted())")
                return false
            }
            guard vueroidScan.clips.contains(where: { $0.mode == "parking_impact_detection" && $0.outputCategory == "Parking Events" }) else {
                print("VERIFY FAIL: Vueroid parking event category missing")
                return false
            }
            guard vueroidScan.clips.contains(where: { $0.mode == "continuous" && $0.outputCategory == "Driving" }) else {
                print("VERIFY FAIL: Vueroid continuous category missing")
                return false
            }
            let vueroidCategoryCounts = Dictionary(
                grouping: vueroidScan.clips.filter { $0.excludedReason == nil },
                by: \.outputCategory
            )
            .mapValues(\.count)
            guard vueroidCategoryCounts["Driving"] == 1,
                  vueroidCategoryCounts["Parking"] == 1,
                  vueroidCategoryCounts["Parking Events"] == 1,
                  vueroidCategoryCounts["Other", default: 0] == 0 else {
                print("VERIFY FAIL: Vueroid output groups wrong: \(vueroidCategoryCounts)")
                return false
            }
            var vueroidFilters = FilterState()
            vueroidFilters.selectedModes = Set(vueroidScan.clips.map(\.mode))
            vueroidFilters.selectedChannels = Set(vueroidScan.clips.map(\.channel))
            vueroidFilters.includeCameraSettings = true
            if let vueroidProfile = vueroidScan.selectedProfile {
                let vueroidPlan = CopyPlanner().makePlan(
                    sourceRoot: vueroidSource,
                    destinationRoot: destination,
                    profile: vueroidProfile,
                    clips: vueroidScan.clips,
                    filters: vueroidFilters
                )
                guard vueroidPlan.supportItems.contains(where: { $0.relativePath == ".boot.log" }) else {
                    print("VERIFY FAIL: Vueroid boot log was not planned")
                    return false
                }
            }

            let thinkwareSource = temp.appendingPathComponent("thinkware-u3000-pro", isDirectory: true)
            try FileManager.default.createDirectory(at: thinkwareSource.appendingPathComponent("SETTING/lang", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: thinkwareSource.appendingPathComponent("cont_rec", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: thinkwareSource.appendingPathComponent(".TWSYS/PIV", isDirectory: true), withIntermediateDirectories: true)
            try Data("Device Name:U3000PRO".utf8).write(to: thinkwareSource.appendingPathComponent("SETTING/lang/ver.dat"))
            try Data(repeating: 6, count: 2048).write(to: thinkwareSource.appendingPathComponent("cont_rec/REC_20260528_175357_F.MP4"))
            try Data(repeating: 7, count: 1024).write(to: thinkwareSource.appendingPathComponent("cont_rec/REC_20260528_175357_R.MP4"))
            try Data(repeating: 8, count: 512).write(to: thinkwareSource.appendingPathComponent(".TWSYS/PIV/PLOC_1_1.JPG"))
            try Data(repeating: 9, count: 512).write(to: thinkwareSource.appendingPathComponent(".TWSYS/PIV/PLOC_2_1.JPG"))

            let thinkwareScan = try scanner.scan(sourceURL: thinkwareSource, profiles: profiles)
            guard thinkwareScan.candidates.first?.profile.id == "thinkware-u3000-pro" else {
                print("VERIFY FAIL: Thinkware U3000 Pro was not top candidate")
                return false
            }
            let thinkwareDownloadableClips = thinkwareScan.clips.filter { $0.excludedReason == nil }
            guard Set(thinkwareDownloadableClips.map(\.channel)) == ["front", "rear"] else {
                print("VERIFY FAIL: Thinkware channels not mapped to front/rear: \(Set(thinkwareDownloadableClips.map(\.channel)).sorted())")
                return false
            }
            guard Set(thinkwareDownloadableClips.map(\.displayChannel)) == ["Front", "Rear"] else {
                print("VERIFY FAIL: Thinkware channel labels wrong: \(Set(thinkwareDownloadableClips.map(\.displayChannel)).sorted())")
                return false
            }
            guard Set(thinkwareDownloadableClips.map(\.displayMode)) == ["Driving"] else {
                print("VERIFY FAIL: Thinkware recording type should display as Driving: \(Set(thinkwareDownloadableClips.map(\.displayMode)).sorted())")
                return false
            }
            guard !thinkwareScan.clips.contains(where: { $0.relativePath.hasPrefix(".TWSYS/") }) else {
                print("VERIFY FAIL: Thinkware hidden .TWSYS internals were scanned")
                return false
            }

            let thinkwareNonProSource = temp.appendingPathComponent("thinkware-u3000", isDirectory: true)
            try FileManager.default.createDirectory(at: thinkwareNonProSource.appendingPathComponent("SETTING/lang", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: thinkwareNonProSource.appendingPathComponent("cont_rec", isDirectory: true), withIntermediateDirectories: true)
            try Data("Device Name:U3000".utf8).write(to: thinkwareNonProSource.appendingPathComponent("SETTING/lang/ver.dat"))
            try Data(repeating: 10, count: 2048).write(to: thinkwareNonProSource.appendingPathComponent("cont_rec/REC_20260528_180000_F.MP4"))

            let thinkwareNonProScan = try scanner.scan(sourceURL: thinkwareNonProSource, profiles: profiles)
            guard thinkwareNonProScan.candidates.first?.profile.id == "thinkware-u3000" else {
                print("VERIFY FAIL: Thinkware U3000 was not top candidate")
                return false
            }

            let progress = CopyProgress(
                totalBytes: 4_000_000,
                copiedBytes: 2_000_000,
                totalFiles: 4,
                completedFiles: 2,
                currentFile: "sample.mp4",
                isRunning: true,
                startedAt: Date(timeIntervalSinceNow: -2),
                updatedAt: Date()
            )
            guard progress.speedText.hasSuffix("MB/s"), progress.estimatedRemainingText.hasPrefix("ETA ") else {
                print("VERIFY FAIL: progress speed or ETA unavailable")
                return false
            }

            print("VERIFY PASS: \(scan.candidates.first?.profile.displayName ?? "unknown") \(plan.items.count) files; Vueroid parking split OK")
            return true
        } catch {
            print("VERIFY FAIL: \(error.localizedDescription)")
            return false
        }
    }

    private static func createSparseFile(at url: URL, size: UInt64) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: size)
        try handle.close()
    }
}
