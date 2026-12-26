import Darwin
import Foundation

/// A download that is interrupted, or a card that is only partly readable, must never look complete.
enum FootageSafetyVerification {
    private final class Observations: @unchecked Sendable {
        var finalNameSeenEarly = false
        var partialSeen = false
    }

    static func run() async throws -> Bool {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("dashcam-offloader-footage-safety-\(UUID().uuidString)", isDirectory: true)
        let card = root.appendingPathComponent("card", isDirectory: true)
        let output = root.appendingPathComponent("output", isDirectory: true)
        let locked = card.appendingPathComponent("DCIM/Locked", isDirectory: true)
        defer {
            chmod(locked.path, 0o755)
            try? fileManager.removeItem(at: root)
        }
        for folder in [locked, output] { try fileManager.createDirectory(at: folder, withIntermediateDirectories: true) }

        // 1. While bytes are written and verified, only a hidden temporary name exists, so
        //    a quit, crash or power loss cannot leave a cut-off clip under its real name.
        let source = card.appendingPathComponent("clip.MP4")
        let destination = output.appendingPathComponent("clip.MP4")
        let contents = Data((0..<4096).map { UInt8($0 % 251) })
        try contents.write(to: source)
        let abandoned = CopyExecutor.partialURL(in: output, pathExtension: "MP4")
        let recent = CopyExecutor.partialURL(in: output, pathExtension: "MP4")
        let userFile = output.appendingPathComponent(".partial-notes.txt")
        for file in [abandoned, recent, userFile] { try Data([1]).write(to: file) }
        CopyExecutor.removeAbandonedPartials(in: output)
        guard fileManager.fileExists(atPath: abandoned.path), fileManager.fileExists(atPath: recent.path) else {
            print("VERIFY FAIL: a temporary file still in use was removed")
            return false
        }
        CopyExecutor.removeAbandonedPartials(in: output, olderThan: -60)
        guard !fileManager.fileExists(atPath: abandoned.path), !fileManager.fileExists(atPath: recent.path),
              fileManager.fileExists(atPath: userFile.path) else {
            print("VERIFY FAIL: abandoned temporary files were kept or another hidden file was removed")
            return false
        }
        try fileManager.removeItem(at: userFile)

        let seen = Observations()
        let observe: @Sendable () -> Void = {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: output.path)) ?? []
            if names.contains("clip.MP4") { seen.finalNameSeenEarly = true }
            if names.contains(where: { $0.hasPrefix(".partial-") }) { seen.partialSeen = true }
        }
        let executor = CopyExecutor(progressHandler: { _ in },
                                    verificationHook: { _, _ in observe() },
                                    beforeChunkHook: { _ in observe() })
        let clip = ClipItem(sourceURL: source, relativePath: "clip.MP4", filename: "clip.MP4", mode: "driving",
                            channel: "front", timestamp: nil, size: Int64(contents.count),
                            extensionLowercased: "mp4", excludedReason: nil)
        let result = await executor.copy(plan: CopyPlan(
            sourceRoot: card, destinationRoot: output, profile: .genericNewDashcam, clips: [clip],
            items: [CopyPlanItem(clip: clip, destinationURL: destination, status: .planned)]))
        guard seen.partialSeen, !seen.finalNameSeenEarly, result.mediaItems.map(\.status) == [.copied],
              try Data(contentsOf: destination) == contents,
              try fileManager.contentsOfDirectory(atPath: output.path) == ["clip.MP4"] else {
            print("VERIFY FAIL: an unfinished download was visible under its final name or left files behind")
            return false
        }

        // 2. Drives without hard links or exclusive rename (exFAT) still publish without overwriting.
        let staged = CopyExecutor.partialURL(in: output, pathExtension: "MP4")
        try Data([7, 7]).write(to: staged)
        let refused: Void? = try? CopyExecutor.publishByReservingName(staged, as: destination)
        let published = output.appendingPathComponent("published.MP4")
        guard refused == nil, try Data(contentsOf: destination) == contents else {
            print("VERIFY FAIL: publishing without hard links replaced an existing clip")
            return false
        }
        try CopyExecutor.publishByReservingName(staged, as: published)
        guard try Data(contentsOf: published) == Data([7, 7]), !fileManager.fileExists(atPath: staged.path) else {
            print("VERIFY FAIL: publishing without hard links did not finish")
            return false
        }

        // 3. An unreadable folder or a capped scan is reported, never silently dropped.
        try contents.write(to: locked.appendingPathComponent("hidden.MP4"))
        guard chmod(locked.path, 0) == 0 else { return false }
        let scan = try CardScanner().scan(sourceURL: card, profiles: [], allowNestedCardRootDiscovery: false)
        guard scan.gaps.unreadablePaths == ["DCIM/Locked"], !scan.gaps.reachedEntryLimit,
              scan.gaps.summary.contains("DCIM/Locked") else {
            print("VERIFY FAIL: an unreadable folder was not reported: \(scan.gaps)")
            return false
        }
        chmod(locked.path, 0o755)
        let complete = try CardScanner().scan(sourceURL: card, profiles: [], allowNestedCardRootDiscovery: false)
        var capped = ScanGaps()
        _ = CardScanner().enumerateFiles(sourceURL: card, entryLimit: 1, gaps: &capped)
        guard complete.gaps.isEmpty, capped.reachedEntryLimit else {
            print("VERIFY FAIL: scan completeness was reported wrongly")
            return false
        }

        guard await verifiesQueue(card: card) else { return false }
        print("VERIFY PASS: unfinished downloads stay hidden, unreadable folders are reported, source locked during a download")
        return true
    }

    @MainActor
    private static func verifiesQueue(card: URL) -> Bool {
        let model = TransferViewModel()
        let first = MountedSource(url: card, name: "Card")
        let second = MountedSource(url: card.appendingPathComponent("DCIM", isDirectory: true), name: "Other")
        model.selectSource(first, scanImmediately: false)

        // 4. The source cannot be swapped or rescanned under a running download.
        model.copyProgress = CopyProgress(totalFiles: 2, isRunning: true)
        model.selectSource(second, scanImmediately: false)
        model.scanSelectedSource()
        model.setImportMode(.regularVideo)
        guard model.selectedSource?.id == first.id, model.copyProgress.isRunning,
              !model.isScanning, model.importMode == .dashcamFootage else {
            print("VERIFY FAIL: changing the source reset a running download")
            return false
        }
        model.copyProgress = CopyProgress()

        // 5. Removing a merged loop row removes it.
        let clips = (1...2).map { index in
            ClipItem(sourceURL: card.appendingPathComponent("GX01000\(index).MP4"), relativePath: "GX01000\(index).MP4",
                     filename: "GX01000\(index).MP4", mode: "driving", channel: "front", timestamp: nil, size: 10,
                     extensionLowercased: "mp4", excludedReason: nil)
        }
        let merged = CopyPlanItem(clip: clips[0], sourceClips: clips, destinationURL: card, status: .planned)
        let single = CopyPlanItem(clip: clips[0], destinationURL: card, status: .planned)
        guard TransferViewModel.itemsAfterExclusion([merged, single], excluded: [merged.id]).map(\.id) == [single.id] else {
            print("VERIFY FAIL: removing a merged loop row did nothing")
            return false
        }
        return true
    }
}
