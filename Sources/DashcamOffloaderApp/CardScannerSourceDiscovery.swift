import Foundation

extension CardScanner {
    func discoverMountedSources(showAllVolumes: Bool = false) -> [MountedSource] {
        let resourceKeys: [URLResourceKey] = [.isDirectoryKey, .volumeIsBrowsableKey, .volumeIsLocalKey]
        let urls = fileManager.mountedVolumeURLs(
            includingResourceValuesForKeys: resourceKeys,
            options: [.skipHiddenVolumes]
        ) ?? fallbackVolumeDirectoryURLs(resourceKeys: resourceKeys)

        return urls
            .filter { url in
                let standardizedURL = url.standardizedFileURL
                guard standardizedURL.path.hasPrefix("/Volumes/") else { return false }
                let values = try? standardizedURL.resourceValues(forKeys: Set(resourceKeys))
                guard values?.isDirectory == true else { return false }
                guard values?.volumeIsBrowsable != false else { return false }
                return shouldShowMountedSource(standardizedURL, showAllVolumes: showAllVolumes)
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { MountedSource(url: $0.standardizedFileURL, name: $0.lastPathComponent) }
    }

    func fallbackVolumeDirectoryURLs(resourceKeys: [URLResourceKey]) -> [URL] {
        let volumesURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        return (try? fileManager.contentsOfDirectory(
            at: volumesURL,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsHiddenFiles]
        )) ?? []
    }

    func mountedSource(forUserSelectedURL url: URL) -> MountedSource {
        let standardizedURL = url.standardizedFileURL
        // A picker choice is intentional. Keep a selected NAS/card subfolder
        // narrow instead of expanding it to the mounted volume root.
        return MountedSource(url: standardizedURL, name: standardizedURL.lastPathComponent)
    }

    func shouldShowMountedSource(_ url: URL, showAllVolumes: Bool) -> Bool {
        if isSystemVolume(url) { return false }
        if showAllVolumes { return true }
        if isNetworkMountedVolume(url) { return false }
        if isObviousNonDashcamVolume(url) { return false }
        return hasDashcamLikeEvidence(url)
    }


    /// Matches the Electron engine's cap. A real dashcam card holds a few thousand
    /// entries; a hostile or mistaken source with millions must not exhaust memory.
    static let maxEnumeratedEntries = 500_000

    func enumerateFiles(sourceURL: URL, entryLimit: Int = CardScanner.maxEnumeratedEntries) throws -> [URL] {
        var gaps = ScanGaps()
        return enumerateFiles(sourceURL: sourceURL, entryLimit: entryLimit, gaps: &gaps)
    }

    /// `gaps` lists what the scan could not read, so a partial list is never presented as the whole card.
    func enumerateFiles(sourceURL: URL, entryLimit: Int = CardScanner.maxEnumeratedEntries, gaps: inout ScanGaps) -> [URL] {
        let unreadable = UnreadablePaths()
        defer { gaps.unreadablePaths = unreadable.paths }
        guard let enumerator = fileManager.enumerator(
            at: sourceURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [],
            errorHandler: { url, _ in
                let relativePath = url.relativePath(from: sourceURL)
                // Root-only system folders on ordinary drives never hold camera footage.
                let isSystemFolder = [".DocumentRevisions-V100", "lost+found"].contains(relativePath)
                if !isSystemFolder, !shouldSkipTraversal(relativePath: relativePath) { unreadable.paths.append(relativePath) }
                return true
            }
        ) else {
            unreadable.paths.append(sourceURL.lastPathComponent)
            return []
        }

        var files: [URL] = []
        var visited = 0
        for case let fileURL as URL in enumerator {
            visited += 1
            if visited > entryLimit {
                gaps.reachedEntryLimit = true
                break
            }
            let relativePath = fileURL.relativePath(from: sourceURL)
            if shouldSkipTraversal(relativePath: relativePath) {
                enumerator.skipDescendants()
                continue
            }

            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            if values?.isRegularFile == true {
                files.append(fileURL)
            }
        }
        return files
    }

    func isSystemVolume(_ url: URL) -> Bool {
        let name = normalizedName(url.lastPathComponent)
        return name == "macintosh hd" ||
            name == "system" ||
            name == "data" ||
            name.hasPrefix("com.apple.")
    }

    func mountedVolumeRoot(containing url: URL) -> URL? {
        let components = url.standardizedFileURL.pathComponents
        guard components.count >= 3, components[1] == "Volumes" else {
            return nil
        }

        return URL(fileURLWithPath: "/Volumes/\(components[2])", isDirectory: true)
    }

    func isObviousNonDashcamVolume(_ url: URL) -> Bool {
        let name = normalizedName(url.lastPathComponent)
        let blockedNameFragments = [
            "time machine",
            "timemachine",
            "backup",
            "backups",
            "carbon copy",
            "superduper",
            "clone",
            "start9",
            "bitcoin"
        ]
        if blockedNameFragments.contains(where: { name.contains($0) }) {
            return true
        }

        let blockedRootItems = [
            "Backups.backupdb",
            ".HFS+ Private Directory Data",
            ".com.apple.timemachine.donotpresent"
        ]
        return blockedRootItems.contains { item in
            fileManager.fileExists(atPath: url.appendingPathComponent(item).path)
        }
    }

    func isNetworkMountedVolume(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey])
        return values?.volumeIsLocal == false
    }

    func hasDashcamLikeEvidence(_ url: URL) -> Bool {
        let rootIndicators: Set<String> = [
            "blackvue",
            "bookmark",
            "config",
            "cont_rec",
            "dcim",
            "event",
            "evt_rec",
            "gps",
            "incabin_rec",
            "inf",
            "manual_rec",
            "motion_timelapse_rec",
            "movie",
            "normal",
            "parking",
            "parking_rec",
            "park",
            "pevent",
            "photo",
            "record",
            "rec",
            "setting",
            "settings",
            "sos_rec",
            "360cardvr",
            "misc",
            "private",
            "video",
            "user"
        ]

        if let rootItems = try? fileManager.contentsOfDirectory(atPath: url.path) {
            for item in rootItems {
                let normalized = normalizedName(item)
                if rootIndicators.contains(normalized) {
                    return true
                }
            }
        }

        var budget = 2_000
        return hasShallowMediaFile(in: url, depth: 0, maxDepth: 5, budget: &budget)
    }

    /// The budget is shared by the whole tree: this runs on the main thread for every mounted volume.
    func hasShallowMediaFile(in url: URL, depth: Int, maxDepth: Int, budget: inout Int) -> Bool {
        guard depth <= maxDepth, budget > 0 else { return false }
        guard let items = try? fileManager.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }

        for item in items {
            guard budget > 0 else { return false }
            budget -= 1

            let relativeName = item.lastPathComponent
            if shouldSkipTraversal(relativePath: relativeName) { continue }

            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values?.isRegularFile == true, isCandidateExtension(item.pathExtension.lowercased()) {
                return true
            }
            if values?.isDirectory == true, hasShallowMediaFile(in: item, depth: depth + 1, maxDepth: maxDepth, budget: &budget) {
                return true
            }
        }
        return false
    }

    func normalizedName(_ value: String) -> String {
        value
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

}
