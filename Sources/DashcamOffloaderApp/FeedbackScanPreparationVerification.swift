import Foundation

/// The background feedback summary must equal the synchronous one, and must never
/// return a result for a card, scan or profile that is no longer the current one.
enum FeedbackScanPreparationVerification {
    @MainActor
    static func run() async throws -> Bool {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("dashcam-offloader-feedback-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        for folder in ["DCIM/Movie", "DCIM/Photo", "Family Trip"] {
            try fileManager.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for file in ["DCIM/Movie/2030_0101_120000_000001F.MP4", "DCIM/Movie/2030_0101_120000_000001R.MP4",
                     "DCIM/Photo/2030_0101_120000_000002F.JPG", "Family Trip/notes.txt"] {
            try Data([1, 2, 3]).write(to: root.appendingPathComponent(file))
        }
        let source = MountedSource(url: root, name: "Synthetic card")
        let scan = try CardScanner().scan(sourceURL: root, profiles: [], allowNestedCardRootDiscovery: false)
        func loadedModel() -> TransferViewModel {
            let model = TransferViewModel()
            model.loadScanResultForVerification(source: source, scanResult: scan)
            return model
        }

        let model = loadedModel()
        guard let synchronous = model.makeFeedbackScanSnapshot(), synchronous.copyableItems > 0,
              !synchronous.directorySummaries.isEmpty, !synchronous.mediaFileSamples.isEmpty,
              await model.prepareFeedbackScanSnapshot() == synchronous,
              await model.confirmedFeedbackScan(preview: synchronous, revision: model.scanRevision) == synchronous else {
            print("VERIFY FAIL: the background feedback summary differs from the synchronous one")
            return false
        }

        // Generated videos (scripts/verify-observed-video.py) also cover the measured evidence.
        if let fixtures = ProcessInfo.processInfo.environment["DASHCAM_SYNTHETIC_VIDEO_FIXTURES"] {
            for label in ["a329t", "multitrack"] {
                let card = URL(fileURLWithPath: fixtures).appendingPathComponent(label)
                let videoScan = try CardScanner().scan(sourceURL: card, profiles: [], allowNestedCardRootDiscovery: false)
                let direct = TransferViewModel(), background = TransferViewModel()
                for model in [direct, background] {
                    model.loadScanResultForVerification(source: MountedSource(url: card, name: "Synthetic video"), scanResult: videoScan)
                }
                let expected = direct.makeFeedbackScanSnapshot()
                guard expected?.evidenceCounts?.measuredVideos ?? 0 > 0,
                      await background.prepareFeedbackScanSnapshot() == expected,
                      direct.inferredLearningChannelSetup == background.inferredLearningChannelSetup else {
                    print("VERIFY FAIL: background video measurements differ for \(label)")
                    return false
                }
            }
            print("VERIFY PASS: background video measurements and channel suggestion equal the synchronous ones")
        }

        // Anything that changes while the card is being read discards the finished result.
        let changes: [(String, @MainActor (TransferViewModel) -> Void)] = [
            ("source", { $0.selectSource(MountedSource(url: root.appendingPathComponent("DCIM"), name: "Other"), scanImmediately: false) }),
            ("rescan", { $0.isScanning = true }),
            ("profile", { $0.selectedProfile = .genericNewDashcam; $0.identifiedCamera = IdentifiedCamera(
                manufacturer: "Synthetic", model: "Changed", evidence: [], isSupported: false) })
        ]
        for (label, change) in changes {
            let changing = loadedModel()
            let stale = await changing.prepareFeedbackScanSnapshot(beforeAcceptanceHook: { change(changing) })
            guard stale == nil else {
                print("VERIFY FAIL: a feedback summary survived a \(label) change")
                return false
            }
        }
        // Same source and files again, but a newer scan revision: the old result is still stale.
        let reselected = loadedModel()
        let revision = reselected.scanRevision
        let superseded = await reselected.prepareFeedbackScanSnapshot(beforeAcceptanceHook: {
            reselected.selectSource(MountedSource(url: root.appendingPathComponent("DCIM"), name: "Other"), scanImmediately: false)
            reselected.loadScanResultForVerification(source: source, scanResult: scan)
        })
        guard reselected.scanRevision != revision, superseded == nil,
              await reselected.confirmedFeedbackScan(preview: synchronous, revision: revision) == nil else {
            print("VERIFY FAIL: a feedback summary from an older scan revision was accepted")
            return false
        }
        let cancelled = Task { await model.prepareFeedbackScanSnapshot() }
        cancelled.cancel()
        guard await cancelled.value == nil else {
            print("VERIFY FAIL: a cancelled feedback summary was returned")
            return false
        }

        // A card that changed after the review is refused before anything is sent.
        try Data([4]).write(to: root.appendingPathComponent("DCIM/Movie/added.txt"))
        model.submitFeedback(kind: .bug, message: "Synthetic", contact: "", includeScan: true,
                             scanSnapshot: synchronous, scanRevisionAtPreview: model.scanRevision)
        guard model.isSubmittingFeedback else {
            print("VERIFY FAIL: submission did not wait for the card check")
            return false
        }
        for _ in 0..<1_000 where model.isSubmittingFeedback { try await Task.sleep(for: .milliseconds(10)) }
        guard !model.isSubmittingFeedback, model.feedbackMessage.contains("has changed") else {
            print("VERIFY FAIL: a card changed after review was not refused: \(model.feedbackMessage)")
            return false
        }
        print("VERIFY PASS: background feedback summary equals the synchronous one and stale results are discarded")
        return true
    }
}
