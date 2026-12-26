import Foundation

enum CopyExecutorVerification {
    static func run() async -> Bool {
        do {
            return try await runCases()
        } catch {
            print("VERIFY FAIL: copy executor verification error: \(error.localizedDescription)")
            return false
        }
    }

    private static func runCases() async throws -> Bool {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("dashcam-offloader-copy-verify-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let sourceRoot = root.appendingPathComponent("source", isDirectory: true)
        let destinationRoot = root.appendingPathComponent("destination", isDirectory: true)
        try fileManager.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: destinationRoot, withIntermediateDirectories: true)

        guard try await verifiesBasicCopy(sourceRoot: sourceRoot, destinationRoot: destinationRoot) else {
            return false
        }
        guard try await verifiesFilenameTimestampApplied(sourceRoot: sourceRoot, destinationRoot: destinationRoot) else {
            return false
        }
        guard try await verifiesSkipExisting(sourceRoot: sourceRoot, destinationRoot: destinationRoot) else {
            return false
        }
        guard try await verifiesSameSizeDestinationConflict(sourceRoot: sourceRoot, destinationRoot: destinationRoot) else {
            return false
        }
        guard try await verifiesMergedExportSkipExisting(sourceRoot: sourceRoot, destinationRoot: destinationRoot) else {
            return false
        }
        guard try await verifiesSizeMismatchFailure(sourceRoot: sourceRoot, destinationRoot: destinationRoot) else {
            return false
        }
        guard try await verifiesCancellationCleanup(sourceRoot: sourceRoot, destinationRoot: destinationRoot) else {
            return false
        }
        guard try await verifiesLargeCopiesBatchProgress(sourceRoot: sourceRoot, destinationRoot: destinationRoot) else {
            return false
        }
        guard try await verifiesOverlappedChecksumFailure(sourceRoot: sourceRoot, destinationRoot: destinationRoot) else {
            return false
        }
        guard try await verifiesCancellationDuringPendingVerification(sourceRoot: sourceRoot, destinationRoot: destinationRoot) else {
            return false
        }
        guard try await verifiesCompletedCopySurvivesLaterCancellation(sourceRoot: sourceRoot, destinationRoot: destinationRoot) else {
            return false
        }

        guard await HostileCardVerification.run() else {
            return false
        }
        guard try await FootageSafetyVerification.run() else {
            return false
        }
        guard try await FeedbackScanPreparationVerification.run() else {
            return false
        }

        return await CopyThroughputVerification.run()
    }

    private static func verifiesBasicCopy(sourceRoot: URL, destinationRoot: URL) async throws -> Bool {
        let source = sourceRoot.appendingPathComponent("basic-copy.MP4")
        let destination = destinationRoot.appendingPathComponent("basic-copy.MP4")
        try Data(repeating: 1, count: 2048).write(to: source)

        let result = await runCopy(
            sourceRoot: sourceRoot,
            destinationRoot: destinationRoot,
            items: [
                item(source: source, relativePath: "basic-copy.MP4", destination: destination, expectedSize: 2048)
            ]
        )
        guard result.mediaItems.count == 1,
              result.mediaItems.first?.status == .copied,
              try fileSize(at: destination) == 2048 else {
            print("VERIFY FAIL: copy executor did not copy a normal file")
            return false
        }
        return true
    }

    private static func verifiesFilenameTimestampApplied(sourceRoot: URL, destinationRoot: URL) async throws -> Bool {
        let source = sourceRoot.appendingPathComponent("20260913_191600_PF.mp4")
        let destination = destinationRoot.appendingPathComponent("20260913_191600_PF.mp4")
        try Data(repeating: 8, count: 2048).write(to: source)
        let recordingDate = Date(timeIntervalSince1970: 1_789_348_560)
        var timestampedClip = clip(source: source, relativePath: source.lastPathComponent, size: 2048)
        timestampedClip.timestamp = recordingDate
        timestampedClip.timestampSource = .filename
        guard timestampedClip.timestampSource == .filename, !timestampedClip.hasSuspiciousTimestamp else {
            print("VERIFY FAIL: timestamp fixture was not eligible for filename-time preservation")
            return false
        }

        let result = await runCopy(
            sourceRoot: sourceRoot,
            destinationRoot: destinationRoot,
            items: [CopyPlanItem(clip: timestampedClip, destinationURL: destination, status: .planned)]
        )
        let copiedDate = try FileManager.default.attributesOfItem(atPath: destination.path)[.modificationDate] as? Date
        guard result.mediaItems.first?.status == .copied,
              let copiedDate,
              abs(copiedDate.timeIntervalSince(recordingDate)) < 1 else {
            print("VERIFY FAIL: copied video did not preserve its reliable filename recording time: expected=\(recordingDate.timeIntervalSince1970), actual=\(copiedDate?.timeIntervalSince1970.description ?? "nil")")
            return false
        }
        return true
    }

    private static func verifiesSkipExisting(sourceRoot: URL, destinationRoot: URL) async throws -> Bool {
        let source = sourceRoot.appendingPathComponent("skip-existing.MP4")
        let destination = destinationRoot.appendingPathComponent("skip-existing.MP4")
        try Data(repeating: 2, count: 1024).write(to: source)
        try Data(repeating: 2, count: 1024).write(to: destination)

        let result = await runCopy(
            sourceRoot: sourceRoot,
            destinationRoot: destinationRoot,
            items: [
                item(source: source, relativePath: "skip-existing.MP4", destination: destination, expectedSize: 1024)
            ]
        )
        let destinationData = try Data(contentsOf: destination)
        guard result.mediaItems.count == 1,
              result.mediaItems.first?.status == .skipped,
              result.mediaItems.first?.message == "Already in destination",
              destinationData == Data(repeating: 2, count: 1024) else {
            print("VERIFY FAIL: copy executor did not skip an existing file without overwriting")
            return false
        }
        return true
    }

    private static func verifiesSameSizeDestinationConflict(sourceRoot: URL, destinationRoot: URL) async throws -> Bool {
        let source = sourceRoot.appendingPathComponent("same-size-conflict.MP4")
        let destination = destinationRoot.appendingPathComponent("same-size-conflict.MP4")
        try Data(repeating: 6, count: 1024).write(to: source)
        try Data(repeating: 7, count: 1024).write(to: destination)

        let result = await runCopy(
            sourceRoot: sourceRoot,
            destinationRoot: destinationRoot,
            items: [item(source: source, relativePath: "same-size-conflict.MP4", destination: destination, expectedSize: 1024)]
        )
        guard result.mediaItems.first?.status == .failed,
              result.mediaItems.first?.message == CopyError.destinationConflict.localizedDescription,
              try Data(contentsOf: destination) == Data(repeating: 7, count: 1024) else {
            print("VERIFY FAIL: copy executor did not preserve a same-size destination conflict")
            return false
        }
        return true
    }

    private static func verifiesMergedExportSkipExisting(sourceRoot: URL, destinationRoot: URL) async throws -> Bool {
        let first = sourceRoot.appendingPathComponent("loop-a.MP4")
        let second = sourceRoot.appendingPathComponent("loop-b.MP4")
        let destination = destinationRoot.appendingPathComponent("merged-loop.MP4")
        try Data(repeating: 3, count: 1024).write(to: first)
        try Data(repeating: 4, count: 1024).write(to: second)
        try Data("existing merged export".utf8).write(to: destination)

        let firstClip = clip(source: first, relativePath: "loop-a.MP4", size: 1024)
        let secondClip = clip(source: second, relativePath: "loop-b.MP4", size: 1024)
        let result = await runCopy(
            sourceRoot: sourceRoot,
            destinationRoot: destinationRoot,
            items: [
                CopyPlanItem(
                    clip: firstClip,
                    sourceClips: [firstClip, secondClip],
                    destinationURL: destination,
                    status: .planned
                )
            ]
        )
        let destinationData = try Data(contentsOf: destination)
        guard result.mediaItems.count == 1,
              result.mediaItems.first?.status == .skipped,
              result.mediaItems.first?.sourceFileCount == 2,
              destinationData == Data("existing merged export".utf8) else {
            print("VERIFY FAIL: copy executor did not skip an existing merged export")
            return false
        }
        return true
    }

    private static func verifiesSizeMismatchFailure(sourceRoot: URL, destinationRoot: URL) async throws -> Bool {
        let source = sourceRoot.appendingPathComponent("size-mismatch.MP4")
        let destination = destinationRoot.appendingPathComponent("size-mismatch.MP4")
        try Data(repeating: 5, count: 512).write(to: source)

        let result = await runCopy(
            sourceRoot: sourceRoot,
            destinationRoot: destinationRoot,
            items: [
                item(source: source, relativePath: "size-mismatch.MP4", destination: destination, expectedSize: 1024)
            ]
        )
        guard result.mediaItems.count == 1,
              result.mediaItems.first?.status == .failed,
              result.mediaItems.first?.message == CopyError.sizeVerificationFailed.localizedDescription,
              !FileManager.default.fileExists(atPath: destination.path) else {
            print("VERIFY FAIL: copy executor did not fail and clean up a size mismatch")
            return false
        }
        return true
    }

    private static func verifiesCancellationCleanup(sourceRoot: URL, destinationRoot: URL) async throws -> Bool {
        let source = sourceRoot.appendingPathComponent("cancel-large.MP4")
        let destination = destinationRoot.appendingPathComponent("cancel-large.MP4")
        try createSparseFile(at: source, size: 128 * 1024 * 1024)

        let cancelBox = await MainActor.run { CopyCancellationBox() }
        let executor = CopyExecutor { progress in
            cancelBox.cancelAfterProgress(progress)
        }
        let plan = plan(
            sourceRoot: sourceRoot,
            destinationRoot: destinationRoot,
            items: [
                item(source: source, relativePath: "cancel-large.MP4", destination: destination, expectedSize: 128 * 1024 * 1024)
            ]
        )
        let task = Task {
            await executor.copy(plan: plan)
        }
        await MainActor.run {
            cancelBox.task = task
        }
        let result = await task.value

        guard result.mediaItems.count == 1,
              result.mediaItems.first?.status == .cancelled,
              !FileManager.default.fileExists(atPath: destination.path) else {
            print("VERIFY FAIL: copy executor did not cancel cleanly and remove the partial destination")
            return false
        }
        return true
    }

    private static func verifiesLargeCopiesBatchProgress(sourceRoot: URL, destinationRoot: URL) async throws -> Bool {
        let source = sourceRoot.appendingPathComponent("batched-progress.MP4")
        let destination = destinationRoot.appendingPathComponent("batched-progress.MP4")
        let byteCount = 24 * 1024 * 1024
        try createSparseFile(at: source, size: UInt64(byteCount))

        let progressBox = await MainActor.run { CopyProgressCounterBox() }
        let executor = CopyExecutor { progress in
            progressBox.observe(progress)
        }
        let result = await executor.copy(plan: plan(
            sourceRoot: sourceRoot,
            destinationRoot: destinationRoot,
            items: [item(source: source, relativePath: source.lastPathComponent, destination: destination, expectedSize: Int64(byteCount))]
        ))
        let copiedByteUpdates = await MainActor.run { progressBox.copiedByteUpdates }

        guard result.mediaItems.first?.status == .copied,
              (2...3).contains(copiedByteUpdates),
              try fileSize(at: destination) == Int64(byteCount) else {
            print("VERIFY FAIL: large copies did not flush bounded progress batches: updates=\(copiedByteUpdates)")
            return false
        }
        return true
    }

    private static func verifiesOverlappedChecksumFailure(sourceRoot: URL, destinationRoot: URL) async throws -> Bool {
        let first = sourceRoot.appendingPathComponent("overlap-first.MP4")
        let second = sourceRoot.appendingPathComponent("overlap-second.MP4")
        let firstDestination = destinationRoot.appendingPathComponent(first.lastPathComponent)
        let secondDestination = destinationRoot.appendingPathComponent(second.lastPathComponent)
        try Data(repeating: 4, count: 1024).write(to: first)
        try Data(repeating: 5, count: 1024).write(to: second)
        let gate = CopyVerificationGate()
        let probe = await MainActor.run { CopyPipelineProbe(gate: gate) }
        let executor = CopyExecutor(progressHandler: { progress in
            probe.observe(progress)
        }, verificationHook: { url, final in
            guard final == firstDestination else { return }
            gate.started.signal()
            guard gate.release.wait(timeout: .now() + 5) == .success else { throw CopyError.checksumVerificationFailed }
            // Same size, different contents: destination SHA256 must reject it.
            try Data(repeating: 9, count: 1024).write(to: url)
        })
        let result = await executor.copy(plan: plan(sourceRoot: sourceRoot, destinationRoot: destinationRoot, items: [
            item(source: first, relativePath: first.lastPathComponent, destination: firstDestination, expectedSize: 1024),
            item(source: second, relativePath: second.lastPathComponent, destination: secondDestination, expectedSize: 1024)
        ]))
        let snapshot = await MainActor.run { (probe.overlapped, probe.completedWhenOverlapped, probe.latest) }
        guard snapshot.0, snapshot.1 == 0, snapshot.2?.completedFiles == 2,
              snapshot.2?.copiedBytes == 2048, snapshot.2?.isRunning == false,
              result.mediaItems.map(\.status) == [.failed, .copied],
              result.mediaItems.first?.message == CopyError.checksumVerificationFailed.localizedDescription,
              !FileManager.default.fileExists(atPath: firstDestination.path),
              try Data(contentsOf: secondDestination) == Data(repeating: 5, count: 1024) else {
            print("VERIFY FAIL: copy did not overlap gated verification or recover from checksum failure")
            return false
        }
        return true
    }

    private static func verifiesCancellationDuringPendingVerification(sourceRoot: URL, destinationRoot: URL) async throws -> Bool {
        let first = sourceRoot.appendingPathComponent("pending-cancel-first.MP4")
        let second = sourceRoot.appendingPathComponent("pending-cancel-second.MP4")
        let firstDestination = destinationRoot.appendingPathComponent(first.lastPathComponent)
        let secondDestination = destinationRoot.appendingPathComponent(second.lastPathComponent)
        try Data(repeating: 1, count: 1024).write(to: first)
        try Data(repeating: 2, count: 1024).write(to: second)
        let gate = CopyVerificationGate()
        let probe = await MainActor.run { CopyPipelineProbe(gate: gate, cancelOnOverlap: true) }
        let executor = CopyExecutor(progressHandler: { progress in
            probe.observe(progress)
        }, verificationHook: { url, final in
            guard final == firstDestination else { return }
            gate.started.signal()
            guard gate.release.wait(timeout: .now() + 5) == .success else { throw CancellationError() }
            // Hold verification until cancellation is observed, not just until Stop is pressed.
            for _ in 0..<500 {
                if Task.isCancelled { throw CancellationError() }
                Thread.sleep(forTimeInterval: 0.001)
            }
            throw CopyError.checksumVerificationFailed
        })
        let task = Task { await executor.copy(plan: plan(sourceRoot: sourceRoot, destinationRoot: destinationRoot, items: [
            item(source: first, relativePath: first.lastPathComponent, destination: firstDestination, expectedSize: 1024),
            item(source: second, relativePath: second.lastPathComponent, destination: secondDestination, expectedSize: 1024)
        ])) }
        await MainActor.run { probe.task = task }
        let result = await task.value
        let overlapped = await MainActor.run { probe.overlapped }
        guard overlapped, result.mediaItems.map(\.status) == [.cancelled, .cancelled],
              !FileManager.default.fileExists(atPath: firstDestination.path),
              !FileManager.default.fileExists(atPath: secondDestination.path) else {
            print("VERIFY FAIL: cancellation during pending verification: overlap=\(overlapped) statuses=\(result.mediaItems.map(\.status)) firstExists=\(FileManager.default.fileExists(atPath: firstDestination.path)) secondExists=\(FileManager.default.fileExists(atPath: secondDestination.path))")
            return false
        }
        return true
    }

    private static func verifiesCompletedCopySurvivesLaterCancellation(sourceRoot: URL, destinationRoot: URL) async throws -> Bool {
        let first = sourceRoot.appendingPathComponent("completed-before-cancel.MP4")
        let second = sourceRoot.appendingPathComponent("cancel-after-completion.MP4")
        let firstDestination = destinationRoot.appendingPathComponent(first.lastPathComponent)
        let secondDestination = destinationRoot.appendingPathComponent(second.lastPathComponent)
        let recordingDate = Date(timeIntervalSince1970: 1_700_000_000)
        try Data(repeating: 3, count: 1024).write(to: first)
        try createSparseFile(at: second, size: 128 * 1024 * 1024)
        var firstClip = clip(source: first, relativePath: first.lastPathComponent, size: 1024)
        firstClip.timestamp = recordingDate
        firstClip.timestampSource = .filename
        let box = await MainActor.run { CompletedCopyCancellationBox(destination: firstDestination, recordingDate: recordingDate) }
        let executor = CopyExecutor { progress in box.cancelAfterNextFileStarts(progress) }
        let task = Task { await executor.copy(plan: plan(sourceRoot: sourceRoot, destinationRoot: destinationRoot, items: [
            CopyPlanItem(clip: firstClip, destinationURL: firstDestination, status: .planned),
            item(source: second, relativePath: second.lastPathComponent, destination: secondDestination, expectedSize: 128 * 1024 * 1024)
        ])) }
        await MainActor.run { box.task = task }
        let result = await task.value
        let cancelled = await MainActor.run { box.cancelled }
        guard cancelled, result.mediaItems.map(\.status) == [.copied, .cancelled],
              try Data(contentsOf: firstDestination) == Data(repeating: 3, count: 1024),
              !FileManager.default.fileExists(atPath: secondDestination.path) else {
            print("VERIFY FAIL: completed and verified copy was not retained when next file was cancelled")
            return false
        }
        return true
    }

    private static func runCopy(sourceRoot: URL, destinationRoot: URL, items: [CopyPlanItem]) async -> CopyRunResult {
        let executor = CopyExecutor { _ in }
        return await executor.copy(plan: plan(sourceRoot: sourceRoot, destinationRoot: destinationRoot, items: items))
    }

    private static func plan(sourceRoot: URL, destinationRoot: URL, items: [CopyPlanItem]) -> CopyPlan {
        CopyPlan(
            sourceRoot: sourceRoot,
            destinationRoot: destinationRoot,
            profile: .genericNewDashcam,
            clips: items.flatMap(\.orderedSourceClips),
            items: items
        )
    }

    private static func item(source: URL, relativePath: String, destination: URL, expectedSize: Int64) -> CopyPlanItem {
        CopyPlanItem(
            clip: clip(source: source, relativePath: relativePath, size: expectedSize),
            destinationURL: destination,
            status: .planned
        )
    }

    private static func clip(source: URL, relativePath: String, size: Int64) -> ClipItem {
        ClipItem(
            sourceURL: source,
            relativePath: relativePath,
            filename: source.lastPathComponent,
            mode: "driving",
            channel: "front",
            timestamp: nil,
            size: size,
            extensionLowercased: source.pathExtension.lowercased(),
            excludedReason: nil
        )
    }

    private static func fileSize(at url: URL) throws -> Int64 {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
        return Int64(size)
    }

    private static func createSparseFile(at url: URL, size: UInt64) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: size)
        try handle.close()
    }

}

@MainActor
private final class CopyPipelineProbe {
    let gate: CopyVerificationGate
    let cancelOnOverlap: Bool
    var task: Task<CopyRunResult, Never>?
    private(set) var overlapped = false
    private(set) var completedWhenOverlapped = -1
    private(set) var latest: CopyProgress?

    init(gate: CopyVerificationGate, cancelOnOverlap: Bool = false) {
        self.gate = gate
        self.cancelOnOverlap = cancelOnOverlap
    }

    func observe(_ progress: CopyProgress) {
        latest = progress
        guard !overlapped, progress.copiedBytes >= 2048 else { return }
        completedWhenOverlapped = progress.completedFiles
        overlapped = gate.started.wait(timeout: .now() + 5) == .success
        if cancelOnOverlap { task?.cancel() }
        gate.release.signal()
    }
}

private final class CopyVerificationGate: @unchecked Sendable {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
}

@MainActor
private final class CompletedCopyCancellationBox {
    var task: Task<CopyRunResult, Never>?
    private let destination: URL
    private let recordingDate: Date
    private(set) var cancelled = false

    init(destination: URL, recordingDate: Date) {
        self.destination = destination
        self.recordingDate = recordingDate
    }

    func cancelAfterNextFileStarts(_ progress: CopyProgress) {
        guard !cancelled, progress.copiedBytes > 1024,
              let actualDate = try? FileManager.default.attributesOfItem(atPath: destination.path)[.modificationDate] as? Date,
              abs(actualDate.timeIntervalSince(recordingDate)) < 1 else { return }
        cancelled = true
        task?.cancel()
    }
}

@MainActor
private final class CopyCancellationBox {
    var task: Task<CopyRunResult, Never>?
    private var didCancel = false

    func cancelAfterProgress(_ progress: CopyProgress) {
        guard !didCancel, progress.copiedBytes > 0 else { return }
        didCancel = true
        task?.cancel()
    }
}

@MainActor
private final class CopyProgressCounterBox {
    private var lastCopiedBytes: Int64 = 0
    private(set) var copiedByteUpdates = 0

    func observe(_ progress: CopyProgress) {
        guard progress.copiedBytes > lastCopiedBytes else { return }
        copiedByteUpdates += 1
        lastCopiedBytes = progress.copiedBytes
    }
}
