import AppKit
import SwiftUI

private enum AppLinks {
    static let privacyPolicyURL = URL(string: "https://dashcam-offloader-updates.vortexradar.workers.dev/dashcam-offloader/privacy")!
}

private extension DateFormatter {
    static let dashcamOffloaderCreatedColumn: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject var viewModel: TransferViewModel
    @State private var isFeedbackPresented = false
    @State private var cardLearningWindow: NSWindow?
    @State private var showDownloadOptions = false
    @State private var showDownloadFilters = false
    @State private var showCameraDetails = false
    @State private var showFileReview = false
    @State private var selectedProfileBrand: String?
    @State private var selectedCatalogModel: CameraModelChoice?
    @State private var reviewSortOrder: [KeyPathComparator<CopyPlanItem>] = [
        KeyPathComparator(\CopyPlanItem.mediaKindSortRank),
        KeyPathComparator(\CopyPlanItem.displayFilename)
    ]
    private let createdDateFormatter = DateFormatter.dashcamOffloaderCreatedColumn

    var body: some View {
        NavigationSplitView {
            sourceList
                .navigationSplitViewColumnWidth(min: 240, ideal: 280)
        } detail: {
            mainPanel
        }
        .toolbar {
            Button {
                viewModel.refreshSources(userInitiated: true)
            } label: {
                Label("Refresh Sources", systemImage: "arrow.clockwise")
            }
            .help("Refresh the source list and rescan mounted cards.")
            Button {
                viewModel.chooseDestinationFolder()
            } label: {
                Label("Download Folder", systemImage: "folder")
            }
            .help("Choose where downloaded footage should be saved.")
            Button {
                viewModel.checkForUpdates(userInitiated: true)
            } label: {
                Label("Check for Updates", systemImage: "arrow.down.circle")
            }
            .labelStyle(.iconOnly)
            .disabled(viewModel.isCheckingForUpdates)
            .accessibilityLabel("Check for Updates")
            .help("Check for Updates")

            Button {
                isFeedbackPresented = true
            } label: {
                Label("Feedback", systemImage: "bubble.left.and.bubble.right")
            }
            .labelStyle(.iconOnly)
            .accessibilityLabel("Feedback")
            .help("Send feedback or report a problem.")
        }
        .sheet(isPresented: $viewModel.isCardHealthDetailsPresented) {
            CardHealthDetailsView(report: viewModel.cardHealthReport)
        }
        .sheet(isPresented: $isFeedbackPresented) {
            FeedbackSheet(viewModel: viewModel)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                viewModel.refreshSourcesAfterActivation()
            }
        }
        .onChange(of: viewModel.selectedSource?.id) { _, _ in
            selectedProfileBrand = nil
            selectedCatalogModel = nil
        }
        .task {
            viewModel.startInitialSourceDiscovery()
            viewModel.startInitialUpdateCheck()
        }
    }

    private var sourceList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sources")
                .font(.title2.bold())
                .padding(.horizontal)
                .padding(.top)

            VStack(alignment: .leading, spacing: 6) {
                Text("Import source")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ImportModeSelector(selection: Binding(
                    get: { viewModel.importMode },
                    set: { viewModel.setImportMode($0) }
                ))
                .disabled(viewModel.copyProgress.isRunning)
            }
            .padding(.horizontal)

            Button {
                viewModel.chooseSourceFolder()
            } label: {
                Label(viewModel.importMode == .dashcamFootage
                    ? "Choose Memory Card..."
                    : "Choose Video Folder...",
                    systemImage: viewModel.importMode == .dashcamFootage
                        ? "externaldrive" : "folder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .padding(.horizontal)

            Toggle("Show all volumes", isOn: Binding(
                get: { viewModel.showAllVolumes },
                set: { viewModel.setShowAllVolumes($0) }
            ))
            .font(.caption)
            .padding(.horizontal)
            .disabled(viewModel.importMode == .regularVideo)

            Text(viewModel.importMode == .regularVideo
                ? "Choose a folder of camera footage. The app only copies from it."
                : (viewModel.showAllVolumes ? "Showing all mounted volumes." : "Only showing locations that look like dashcam footage sources."))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal)

            if viewModel.mountedSources.isEmpty {
                Text(viewModel.showAllVolumes ? "No mounted sources found. Choose a card or folder manually." : "No dashcam-like sources found. Use Show all volumes or choose a card manually.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(viewModel.mountedSources) { source in
                            sourceRow(source)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                }
            }

            VStack(spacing: 8) {
                Button {
                    viewModel.refreshSources(userInitiated: true)
                } label: {
                    Label("Refresh Sources", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    viewModel.scanSelectedSource()
                } label: {
                    Label(viewModel.isScanning ? "Scanning" : "Rescan Selected Card", systemImage: "waveform.path.ecg")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.selectedSource == nil || viewModel.isScanning || viewModel.copyProgress.isRunning)

                if !viewModel.hiddenSourceVolumeNames.isEmpty {
                    Menu("Hidden storage volumes") {
                        ForEach(viewModel.hiddenSourceVolumeNames, id: \.path) { volume in
                            Button("Show \(volume.name)") {
                                viewModel.restoreSourceVolume(at: volume.path)
                            }
                        }
                    }
                    .font(.caption)
                }
            }
            .padding([.horizontal, .bottom])
        }
    }

    private func sourceRow(_ source: MountedSource) -> some View {
        let isSelected = viewModel.selectedSource?.id == source.id
        let iconName = isSelected ? "checkmark.circle.fill" : "externaldrive"
        let iconColor = isSelected ? Color.accentColor : Color.secondary
        let backgroundColor = isSelected ? Color.accentColor.opacity(0.12) : Color.clear

        return Button {
            viewModel.selectSource(source)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .foregroundStyle(iconColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.name)
                        .font(.headline)
                    Text(source.displayPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .background(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            Button {
                viewModel.showSourceInFinder(source)
            } label: {
                Label("Show in Finder", systemImage: "folder")
            }

            Divider()

            Button {
                viewModel.renameSource(source)
            } label: {
                Label("Rename", systemImage: "pencil")
            }

            Button {
                viewModel.ejectSource(source)
            } label: {
                Label("Eject", systemImage: "eject")
            }
            .disabled(viewModel.copyProgress.isRunning)

            Button {
                viewModel.hideSourceVolume(source)
            } label: {
                Label("Hide from Sources", systemImage: "eye.slash")
            }
            .disabled(viewModel.copyProgress.isRunning)
        }
    }

    private var mainPanel: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    sourceSection
                    Divider()
                    destinationSection
                    Divider()
                    downloadOptionsSection
                    filtersSection
                    planSection
                    resultsSection
                }
                .padding(24)
            }

            footer
        }
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(viewModel.importMode == .dashcamFootage ? "Memory card" : "Video folder",
                          systemImage: viewModel.importMode == .dashcamFootage ? "externaldrive" : "folder")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(viewModel.selectedSource?.name ?? "No source selected")
                        .font(.title2.bold())
                    if let source = viewModel.selectedSource {
                        Text(source.displayPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .help(source.displayPath)
                    }
                }
                Spacer()
                Button {
                    viewModel.chooseSourceFolder()
                } label: {
                    Label("Change…", systemImage: "folder")
                }
                .accessibilityLabel("Change source")
                .disabled(viewModel.copyProgress.isRunning)
            }

            Text("Original files stay on the source. The app only reads from it.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !viewModel.scanSummary.gaps.isEmpty {
                Label("Scan incomplete. \(viewModel.scanSummary.gaps.summary) Check this card before erasing it.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if viewModel.scanSummary.hasScan {
                Text(cameraDetectionTitle)
                    .font(.headline)
                FlowLayout(spacing: 16) {
                    Label("\(viewModel.scanSummary.scannedFiles) scanned", systemImage: "doc")
                    Label("\(viewModel.scanSummary.copyableItems) downloadable", systemImage: "checkmark.circle")
                    Label("\(viewModel.scanSummary.excludedItems) excluded", systemImage: "nosign")
                }
                .font(.callout.monospacedDigit())

                if viewModel.isCheckingCardHealth || viewModel.cardHealthReport.didComplete {
                    cardHealthSection
                }

                DisclosureGroup("Camera details & profile", isExpanded: $showCameraDetails) {
                    detectionSection
                        .padding(.top, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var cardHealthSection: some View {
        if viewModel.isCheckingCardHealth {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking video readability and camera-channel consistency…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            let report = viewModel.cardHealthReport
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    report.hasWarnings ? "Possible card problems found" : "No obvious card health issues found",
                    systemImage: report.hasWarnings ? "exclamationmark.triangle.fill" : "checkmark.shield.fill"
                )
                .font(.subheadline.bold())
                .foregroundStyle(report.hasWarnings ? Color.orange : Color.green)

                ForEach(Array(report.issues.prefix(5))) { issue in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issue.title)
                            .font(.caption.bold())
                        Text(issue.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if report.issues.count > 5 {
                    Text("And \(report.issues.count - 5) more issue\(report.issues.count - 5 == 1 ? "" : "s").")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if report.hasWarnings {
                    Button("View All Issues…") { viewModel.isCardHealthDetailsPresented = true }
                }

                Text(cardHealthCoverageText(report))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func cardHealthCoverageText(_ report: CardHealthReport) -> String {
        let checked = "Checked the headers, duration, and video tracks of \(report.checkedVideoCount) MP4/MOV file\(report.checkedVideoCount == 1 ? "" : "s"), plus exact-second filename channel groups (not confirmed synchronized events)."
        guard report.skippedContainerCount > 0 else { return checked }
        return "\(checked) \(report.skippedContainerCount) video file\(report.skippedContainerCount == 1 ? " uses" : "s use") another container, so only channel consistency was checked for \(report.skippedContainerCount == 1 ? "it" : "them")."
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Download your footage")
                    .font(.largeTitle.bold())
                Text(viewModel.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if viewModel.isScanning {
                ProgressView()
                    .controlSize(.large)
            }
        }
    }

    private var detectionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if viewModel.profiles.isEmpty {
                Text("No profiles loaded")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(cameraDetectionTitle)
                        .font(.headline)
                    Text(cameraDetectionDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    compactProfileMenu(
                        title: activeProfileBrand ?? "Brand",
                        placeholder: "Brand",
                        options: viewModel.cameraModelsByBrand.map(\.brand)
                    ) { brand in
                        selectedProfileBrand = brand
                        selectedCatalogModel = nil
                    }

                    cameraModelMenu
                    .disabled(activeProfileBrand == nil)
                }
                .fixedSize(horizontal: true, vertical: false)

                if let activeCameraChoice,
                   let technicalDetails = activeCameraChoice.knownModel {
                    Divider()
                    cameraTechnicalDetails(technicalDetails, choice: activeCameraChoice)
                }

                if shouldShowLearnCardPrompt {
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(learnCardPromptTitle)
                                .font(.subheadline.bold())
                            Text(learnCardPromptDetail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            presentCardLearningWindow()
                        } label: {
                            Label("Review & Submit", systemImage: "graduationcap")
                        }
                        .disabled(viewModel.isScanning || !viewModel.scanSummary.hasScan)
                    }
                }
            }
        }
    }

    private var cameraDetectionTitle: String {
        guard viewModel.scanSummary.hasScan else {
            return "Waiting for a card scan"
        }
        if let selectedCatalogModel {
            return "Selected \(selectedCatalogModel.brand) \(selectedCatalogModel.model)"
        }
        if let identifiedCamera = viewModel.identifiedCamera,
           !identifiedCamera.isSupported {
            return "Likely \(identifiedCamera.displayName); card profile not verified"
        }
        if viewModel.selectedProfile?.id == DashcamProfile.genericNewDashcam.id {
            return "Unrecognized dashcam, generic download ready"
        }
        if let profile = viewModel.selectedProfile {
            return viewModel.selectedProfileWasManuallyChosen
                || (profile.status == "manual_only" && !isAutomaticallyIdentifiedProfile)
                ? "Manually selected \(profile.displayName)"
                : "Detected \(profile.displayName)"
        }
        return "No camera profile selected"
    }

    private var isAutomaticallyIdentifiedProfile: Bool {
        guard let profile = viewModel.selectedProfile,
              !viewModel.selectedProfileWasManuallyChosen,
              let camera = viewModel.identifiedCamera,
              camera.isSupported,
              camera.manufacturer == profile.manufacturer else { return false }
        // The main-unit profile intentionally has a narrower label than the camera.
        let model = profile.id == "ddpai-z100-master-main" ? "Z100 Master" : profile.model
        return camera.model == model
    }

    private var isAutomaticallyIdentifiedZ100Main: Bool {
        viewModel.selectedProfile?.id == "ddpai-z100-master-main"
            && isAutomaticallyIdentifiedProfile
    }

    private var cameraDetectionDetail: String {
        guard viewModel.scanSummary.hasScan else {
            return "Choose a memory card to identify its footage."
        }
        if selectedCatalogModel != nil || viewModel.identifiedCamera?.isSupported == false {
            return "Known model. The card layout still needs verification."
        }
        if viewModel.selectedProfile?.id == DashcamProfile.genericNewDashcam.id {
            return "Generic download is ready. Submitting the scan is optional."
        }
        if viewModel.selectedProfile?.id == "ddpai-z100-master-main" {
            return isAutomaticallyIdentifiedZ100Main
                ? (viewModel.componentMetadata.exactLoggingModel == "Z100 Master"
                    ? "Structured device-info log identified this main-unit card, with front-video layout evidence. Log firmware observations may be historical. Inside is telephoto; optional rear is counted only when recorded. Separate cabin cards are not mapped by this profile."
                    : "Exact front model stamp identified this main-unit card. Inside is telephoto; optional rear is counted only when recorded. Separate cabin cards are not mapped by this profile.")
                : "Manually selected main-unit card: inside is telephoto; front S_ and rear Q_ videos are time-lapse parking. Confirm the model and main-unit card. Do not use for a separate cabin/accessory card."
        }
        if let profile = viewModel.selectedProfile {
            return viewModel.selectedProfileWasManuallyChosen
                || (profile.status == "manual_only" && !isAutomaticallyIdentifiedProfile)
                ? "Manually selected profile ready. Submit this card only if it has new modes or settings."
                : "Detected profile ready. Submit this card only if it has new modes or settings."
        }
        return "Choose a camera, or download with generic detection."
    }

    private var activeProfileBrand: String? {
        CameraSelectionPresentation.activeBrand(
            explicitBrand: selectedProfileBrand,
            catalogBrand: selectedCatalogModel?.brand,
            selectedProfile: viewModel.selectedProfile,
            identifiedCamera: viewModel.identifiedCamera,
            availableBrands: Set(viewModel.cameraModelsByBrand.map(\.brand))
        )
    }

    private var modelsForActiveBrand: [CameraModelChoice] {
        guard let activeProfileBrand else { return [] }
        return viewModel.cameraModelsByBrand.first(where: { $0.brand == activeProfileBrand })?.models ?? []
    }

    private var activeProfileModelTitle: String? {
        if let selectedCatalogModel,
           selectedCatalogModel.brand == activeProfileBrand {
            return selectedCatalogModel.model
        }
        guard let selectedProfile = viewModel.selectedProfile,
              selectedProfile.displayManufacturer == activeProfileBrand else {
            if let identifiedCamera = viewModel.identifiedCamera,
               !identifiedCamera.isSupported,
               identifiedCamera.displayManufacturer == activeProfileBrand {
                return identifiedCamera.model
            }
            return nil
        }
        return selectedProfile.model
    }

    private var activeCameraChoice: CameraModelChoice? {
        guard let activeProfileModelTitle else { return nil }
        return modelsForActiveBrand.first { $0.model == activeProfileModelTitle }
    }

    @ViewBuilder
    private func cameraTechnicalDetails(
        _ details: KnownDashcamModel,
        choice: CameraModelChoice
    ) -> some View {
        DisclosureGroup("Camera technical details") {
            VStack(alignment: .leading, spacing: 8) {
                cameraDetailRow(
                    "Support",
                    choice.isCatalogOnly
                        ? "Manual selection; exact automatic detection is not yet verified"
                        : "Camera profile included"
                )
                if let channels = details.channels {
                    cameraDetailRow("Model channel capacity", String(channels))
                }
                if !details.channelRoles.isEmpty {
                    cameraDetailRow(
                        "Camera positions",
                        details.channelRoles.map(cameraRoleLabel).joined(separator: ", ")
                    )
                }
                ForEach(orderedCameraDetails(details.channelResolutions, roles: details.channelRoles), id: \.key) { item in
                    cameraDetailRow("\(cameraRoleLabel(item.key)) video", item.value)
                }
                ForEach(orderedCameraDetails(details.channelSensors, roles: details.channelRoles), id: \.key) { item in
                    cameraDetailRow("\(cameraRoleLabel(item.key)) sensor", item.value)
                }
                if !details.sensorNotes.isEmpty {
                    cameraDetailRow("Hardware notes", details.sensorNotes.joined(separator: ", "))
                }
                if !details.parkingModes.isEmpty {
                    cameraDetailRow("Parking features", details.parkingModes.joined(separator: ", "))
                }
                Text("Specifications show currently documented or observed configurations. Camera settings and regional variants can differ.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
            .padding(.top, 8)
        }
        .font(.caption)
    }

    private func cameraDetailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func orderedCameraDetails(
        _ values: [String: String],
        roles: [String]
    ) -> [(key: String, value: String)] {
        let roleOrder = Dictionary(uniqueKeysWithValues: roles.enumerated().map { ($0.element, $0.offset) })
        return values.map { (key: $0.key, value: $0.value) }.sorted { lhs, rhs in
            let lhsRank = roleOrder[lhs.key] ?? Int.max
            let rhsRank = roleOrder[rhs.key] ?? Int.max
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            return lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
        }
    }

    private func cameraRoleLabel(_ role: String) -> String {
        role.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private var cameraModelMenu: some View {
        let supported = modelsForActiveBrand.filter { !$0.isCatalogOnly }
        let needsCardScan = modelsForActiveBrand.filter(\.isCatalogOnly)

        return Menu {
            if !supported.isEmpty {
                Section("Supported profiles") {
                    ForEach(supported, id: \.model) { choice in
                        Button(choice.model) {
                            selectCameraChoice(choice)
                        }
                    }
                }
            }
            if !needsCardScan.isEmpty {
                Section("Known models · Need card scan") {
                    ForEach(needsCardScan, id: \.model) { choice in
                        Button(choice.model) {
                            selectCameraChoice(choice)
                        }
                    }
                }
            }
            Divider()
            Button("New model...") {
                selectedCatalogModel = nil
                viewModel.selectProfile(.genericNewDashcam)
            }
        } label: {
            HStack(spacing: 6) {
                Text(activeProfileModelTitle ?? "Model")
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .menuStyle(.borderlessButton)
    }

    private func selectCameraChoice(_ choice: CameraModelChoice) {
        selectedProfileBrand = choice.brand
        if let profile = choice.profile {
            selectedCatalogModel = nil
            viewModel.selectProfile(profile)
        } else {
            selectedCatalogModel = choice
            viewModel.selectProfile(.genericNewDashcam)
        }
    }

    private func compactProfileMenu(
        title: String?,
        placeholder: String,
        options: [String],
        footerOptions: [String] = [],
        action: @escaping (String) -> Void
    ) -> some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button(option) {
                    action(option)
                }
            }
            if !footerOptions.isEmpty {
                Divider()
                ForEach(footerOptions, id: \.self) { option in
                    Button(option) {
                        action(option)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(title ?? placeholder)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .menuStyle(.borderlessButton)
    }

    private func presentCardLearningWindow() {
        if let cardLearningWindow, cardLearningWindow.isVisible {
            cardLearningWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Improve Camera Support"
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(rootView: CardLearningSheet(
            viewModel: viewModel,
            selectedBrand: activeProfileBrand,
            selectedCatalogModel: selectedCatalogModel,
            onClose: { [weak window] in
                window?.close()
            }
        ))
        cardLearningWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private var shouldShowLearnCardPrompt: Bool {
        viewModel.scanSummary.hasScan
    }

    private var learnCardPromptTitle: String {
        if let selectedCatalogModel {
            return "Help verify \(selectedCatalogModel.model)"
        }
        if let identifiedCamera = viewModel.identifiedCamera,
           !identifiedCamera.isSupported {
            return "Help verify \(identifiedCamera.model)"
        }
        if viewModel.selectedProfile?.id == DashcamProfile.genericNewDashcam.id || viewModel.selectedProfile == nil {
            return "Help add support for this dashcam"
        }
        return "Help improve this camera profile"
    }

    private var learnCardPromptDetail: String {
        if selectedCatalogModel != nil || viewModel.identifiedCamera?.isSupported == false {
            return "Optional. We know this model exists, but still need privacy-safe card evidence for its folders, filenames, channels, recording modes, resolutions, and bitrates. You can review everything before submitting."
        }
        if viewModel.selectedProfile?.id == DashcamProfile.genericNewDashcam.id || viewModel.selectedProfile == nil {
            return "Optional. Downloading still works. Sharing this helps the app better understand this dashcam, including its recording modes, channels, and clip types."
        }
        return "Optional. Sharing this setup helps improve compatibility for this dashcam, including its channels, parking modes, resolutions, and clip types."
    }

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Download folder", systemImage: "folder")
                .font(.headline)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(viewModel.destinationURL?.path ?? "No download folder selected")
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Copies are saved here. Matching files are skipped; conflicting files are not overwritten.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack {
                        Button {
                            viewModel.openOutputDirectory()
                        } label: {
                            Label("Open Folder", systemImage: "folder.fill")
                        }
                        .disabled(viewModel.destinationURL == nil)

                        Button {
                            viewModel.chooseDestinationFolder()
                        } label: {
                            Label("Change…", systemImage: "folder")
                        }
                        .accessibilityLabel("Change download folder")
                        .disabled(viewModel.copyProgress.isRunning)
                    }
                }

                if viewModel.destinationURL == nil {
                    Label("Choose a download folder to enable downloading.", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

            }
        }
    }

    private var downloadOptionsSection: some View {
        DisclosureGroup("Download options", isExpanded: $showDownloadOptions) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Open download folder when complete", isOn: $viewModel.openDestinationWhenComplete)
                    .disabled(viewModel.destinationURL == nil)
                if viewModel.recognizesFourChannelFootage {
                    Toggle("Create five-angle Final Cut multicams after download", isOn: $viewModel.createMulticamWhenComplete)
                        .disabled(viewModel.copyProgress.isRunning || viewModel.isCreatingMulticam)
                }
                Button("Create Final Cut Multicams from Folder...") {
                    viewModel.chooseMulticamFolder()
                }
                .disabled(viewModel.copyProgress.isRunning || viewModel.isCreatingMulticam)
                Text("Four camera views plus a 2×2 grid. Filename alignment, no audio analysis.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !viewModel.multicamMessage.isEmpty {
                    Text(viewModel.multicamMessage)
                        .font(.caption)
                        .textSelection(.enabled)
                }
                if viewModel.lastMulticamURL != nil {
                    Button("Open Multicams in Final Cut") { viewModel.openMulticam() }
                }

                HStack(spacing: 8) {
                    Text("Video filename suffix")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(
                        "Optional text appended to the end of the file name",
                        text: Binding(
                            get: { viewModel.outputNamingOptions.videoFilenameSuffix },
                            set: { viewModel.setVideoFilenameSuffix($0) }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                }
                Toggle("Eject card when complete", isOn: $viewModel.ejectSourceWhenComplete)
                    .disabled(viewModel.selectedSource == nil)
            }
            .padding(.top, 8)
        }
    }

    private var filtersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if viewModel.scanSummary.hasScan {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Active filters")
                        .font(.callout.weight(.semibold))
                    ForEach(TransferFilterSummary.lines(
                        filters: viewModel.filters,
                        hasVideos: viewModel.hasVideoItems,
                        hasPhotos: viewModel.hasPhotoItems,
                        hasGPS: viewModel.hasGPSItems,
                        modes: viewModel.availableModes,
                        channels: viewModel.availableChannels
                    ), id: \.self) { line in
                        Text(line)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            downloadFiltersDisclosure
        }
    }

    private var downloadFiltersDisclosure: some View {
        DisclosureGroup("Filters & extras", isExpanded: $showDownloadFilters) {
            VStack(alignment: .leading, spacing: 14) {
                if viewModel.scanSummary.hasScan {
                    cardSelectionControls
                    Divider()
                }
                Picker("Date range", selection: Binding(
                    get: { viewModel.filters.datePreset },
                    set: { viewModel.setDatePreset($0) }
                )) {
                    ForEach(DateFilterPreset.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                .pickerStyle(.menu)

                if viewModel.filters.datePreset == .custom {
                    DatePicker("From", selection: Binding(
                        get: { viewModel.filters.startDate },
                        set: { viewModel.setCustomStartDate($0) }
                    ), displayedComponents: .date)
                    DatePicker("Through", selection: Binding(
                        get: { viewModel.filters.endDate },
                        set: { viewModel.setCustomEndDate($0) }
                    ), displayedComponents: .date)
                }

                if viewModel.shouldShowGoProLoopGroupOption {
                    Picker("Looping videos", selection: Binding(
                        get: { viewModel.filters.goProLoopGroupOutput },
                        set: { viewModel.setGoProLoopGroupOutput($0) }
                    )) {
                        ForEach(GoProLoopGroupOutput.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.menu)
                    Text("GoPro records long looping videos as chained segments. The merged clip combines each chain into one video.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()

                Text("Separate GPS files are copied when the card exposes them. Cameras that embed GPS in video files keep that data with the clip.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Organize downloads", selection: Binding(
                    get: { viewModel.filters.outputOrganizationMode },
                    set: { viewModel.setOutputOrganizationMode($0) }
                )) {
                    ForEach(OutputOrganizationMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                Text(viewModel.filters.outputOrganizationMode.helpText)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Copy camera settings and boot logs", isOn: Binding(
                    get: { viewModel.filters.includeCameraSettings },
                    set: { viewModel.filters.includeCameraSettings = $0; viewModel.rebuildPlan() }
                ))
                Text("Copies Config/Settings folders and boot logs into a separate Camera Settings folder for troubleshooting.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)
        }
    }

    private func checkboxGrid(
        title: String,
        values: [String],
        selected: Binding<Set<String>>,
        display: @escaping (String) -> String,
        onChange: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            if values.isEmpty {
                Text("Scan a source to populate this filter")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], alignment: .leading) {
                    ForEach(values, id: \.self) { value in
                        Toggle(display(value), isOn: Binding(
                            get: { selected.wrappedValue.contains(value) },
                            set: { isOn in
                                if isOn {
                                    selected.wrappedValue.insert(value)
                                } else {
                                    selected.wrappedValue.remove(value)
                                }
                                onChange()
                            }
                        ))
                    }
                }
            }
        }
    }

    private var planSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(viewModel.copyPlan?.selectedFileCount ?? 0) files in queue")
                Text(viewModel.copyPlan?.selectedBytes.formattedBytes ?? "0 bytes")
                    .foregroundStyle(.secondary)
            }
            .font(.callout.monospacedDigit())
            DisclosureGroup("File review", isExpanded: $showFileReview) {
                VStack(alignment: .leading, spacing: 12) {
                    FlowLayout(spacing: 10) {
                        if !viewModel.selectedQueueItemIDs.isEmpty {
                            Text("\(viewModel.selectedQueueItemIDs.count) selected")
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            viewModel.removeSelectedQueueItems()
                        } label: {
                            Label("Remove Selected", systemImage: "minus.circle")
                        }
                        .disabled(viewModel.selectedQueueItemIDs.isEmpty || viewModel.copyProgress.isRunning)

                        Button {
                            viewModel.restoreQueuedFiles()
                        } label: {
                            Label("Reset Queue", systemImage: "arrow.counterclockwise")
                        }
                        .disabled(viewModel.copyProgress.isRunning)

                        Button {
                            viewModel.rebuildPlan()
                        } label: {
                            Label("Refresh Preview", systemImage: "doc.text.magnifyingglass")
                        }
                        .disabled(viewModel.selectedProfile == nil || viewModel.copyProgress.isRunning)
                    }

                    if viewModel.destinationURL == nil {
                        Label("Download folder required before copying", systemImage: "folder.badge.questionmark")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if viewModel.queueAlreadyExistingCount > 0 {
                        Label("\(viewModel.queueAlreadyExistingCount) of these files are already in the download folder and will be skipped", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let total = viewModel.copyPlan?.items.count, total > Self.reviewRowLimit {
                        Label("Showing \(Self.reviewRowLimit) of \(total) files. Select All covers only the files shown. To download everything, leave nothing selected.", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    reviewTable
                        .frame(minHeight: 220)
                }
                .padding(.top, 8)
            }
        }
    }

    private static let reviewRowLimit = 250

    @ViewBuilder
    private var reviewTable: some View {
        let allItems = viewModel.copyPlan?.items ?? []
        let items = Array(allItems.sorted(using: reviewSortOrder).prefix(Self.reviewRowLimit))
        let shouldShowCreatedColumn = allItems.contains { $0.displayCreatedAt != nil }
        if viewModel.shouldShowChannelFilter && shouldShowCreatedColumn {
            Table(items, selection: $viewModel.selectedQueueItemIDs, sortOrder: $reviewSortOrder) {
                TableColumn("File", value: \.displayFilename) { item in
                    Text(item.displayFilename)
                        .lineLimit(1)
                        .foregroundStyle(item.alreadyExistsAtDestination ? .secondary : .primary)
                }
                .width(min: 120, ideal: 170)

                TableColumn("Source", value: \.displaySource) { item in
                    Text(item.displaySource)
                        .font(.caption)
                        .lineLimit(1)
                }
                .width(min: 120, ideal: 170)

                TableColumn("Mode", value: \.displayModeLabel) { item in
                    Text(item.displayModeLabel)
                }
                .width(min: 90, ideal: 130)

                TableColumn("Folder", value: \.displayFolderLabel) { item in
                    Text(item.displayFolderLabel)
                }
                .width(min: 90, ideal: 130)

                TableColumn("Channel", value: \.displayChannelLabel) { item in
                    Text(item.displayChannelLabel)
                }
                .width(min: 80, ideal: 110)

                TableColumn("Created", value: \.createdAtSortValue) { item in
                    Text(item.displayCreatedAt.map(createdDateFormatter.string(from:)) ?? "-")
                        .font(.caption)
                }
                .width(min: 120, ideal: 150)

                TableColumn("Download Folder", value: \.displayDownloadFolder) { item in
                    Text(item.displayDownloadFolder)
                        .font(.caption)
                        .lineLimit(1)
                }
                .width(min: 130, ideal: 180)

                TableColumn("Size", value: \.displaySize) { item in
                    Text(item.displaySize.formattedBytes)
                }
                .width(min: 80, ideal: 95)
            }
        } else if viewModel.shouldShowChannelFilter {
            Table(items, selection: $viewModel.selectedQueueItemIDs, sortOrder: $reviewSortOrder) {
                TableColumn("File", value: \.displayFilename) { item in
                    Text(item.displayFilename)
                        .lineLimit(1)
                        .foregroundStyle(item.alreadyExistsAtDestination ? .secondary : .primary)
                }
                .width(min: 120, ideal: 170)

                TableColumn("Source", value: \.displaySource) { item in
                    Text(item.displaySource)
                        .font(.caption)
                        .lineLimit(1)
                }
                .width(min: 120, ideal: 170)

                TableColumn("Mode", value: \.displayModeLabel) { item in
                    Text(item.displayModeLabel)
                }
                .width(min: 90, ideal: 130)

                TableColumn("Folder", value: \.displayFolderLabel) { item in
                    Text(item.displayFolderLabel)
                }
                .width(min: 90, ideal: 130)

                TableColumn("Channel", value: \.displayChannelLabel) { item in
                    Text(item.displayChannelLabel)
                }
                .width(min: 80, ideal: 110)

                TableColumn("Download Folder", value: \.displayDownloadFolder) { item in
                    Text(item.displayDownloadFolder)
                        .font(.caption)
                        .lineLimit(1)
                }
                .width(min: 130, ideal: 180)

                TableColumn("Size", value: \.displaySize) { item in
                    Text(item.displaySize.formattedBytes)
                }
                .width(min: 80, ideal: 95)
            }
        } else if shouldShowCreatedColumn {
            Table(items, selection: $viewModel.selectedQueueItemIDs, sortOrder: $reviewSortOrder) {
                TableColumn("File", value: \.displayFilename) { item in
                    Text(item.displayFilename)
                        .lineLimit(1)
                        .foregroundStyle(item.alreadyExistsAtDestination ? .secondary : .primary)
                }
                .width(min: 120, ideal: 170)

                TableColumn("Source", value: \.displaySource) { item in
                    Text(item.displaySource)
                        .font(.caption)
                        .lineLimit(1)
                }
                .width(min: 120, ideal: 170)

                TableColumn("Mode", value: \.displayModeLabel) { item in
                    Text(item.displayModeLabel)
                }
                .width(min: 90, ideal: 130)

                TableColumn("Folder", value: \.displayFolderLabel) { item in
                    Text(item.displayFolderLabel)
                }
                .width(min: 90, ideal: 130)

                TableColumn("Created", value: \.createdAtSortValue) { item in
                    Text(item.displayCreatedAt.map(createdDateFormatter.string(from:)) ?? "-")
                        .font(.caption)
                }
                .width(min: 120, ideal: 150)

                TableColumn("Download Folder", value: \.displayDownloadFolder) { item in
                    Text(item.displayDownloadFolder)
                        .font(.caption)
                        .lineLimit(1)
                }
                .width(min: 130, ideal: 180)

                TableColumn("Size", value: \.displaySize) { item in
                    Text(item.displaySize.formattedBytes)
                }
                .width(min: 80, ideal: 95)
            }
        } else {
            Table(items, selection: $viewModel.selectedQueueItemIDs, sortOrder: $reviewSortOrder) {
                TableColumn("File", value: \.displayFilename) { item in
                    Text(item.displayFilename)
                        .lineLimit(1)
                        .foregroundStyle(item.alreadyExistsAtDestination ? .secondary : .primary)
                }
                .width(min: 120, ideal: 170)

                TableColumn("Source", value: \.displaySource) { item in
                    Text(item.displaySource)
                        .font(.caption)
                        .lineLimit(1)
                }
                .width(min: 120, ideal: 170)

                TableColumn("Mode", value: \.displayModeLabel) { item in
                    Text(item.displayModeLabel)
                }
                .width(min: 90, ideal: 130)

                TableColumn("Folder", value: \.displayFolderLabel) { item in
                    Text(item.displayFolderLabel)
                }
                .width(min: 90, ideal: 130)

                TableColumn("Download Folder", value: \.displayDownloadFolder) { item in
                    Text(item.displayDownloadFolder)
                        .font(.caption)
                        .lineLimit(1)
                }
                .width(min: 130, ideal: 180)

                TableColumn("Size", value: \.displaySize) { item in
                    Text(item.displaySize.formattedBytes)
                }
                .width(min: 80, ideal: 95)
            }
        }
    }

    private var fileTypeToggles: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("File Types")
                .font(.headline)
            HStack(spacing: 18) {
                Toggle("Videos", isOn: Binding(
                    get: { viewModel.areVideosIncluded },
                    set: { viewModel.setIncludeVideos($0) }
                ))
                .disabled(!viewModel.hasVideoItems)

                Toggle("Photos", isOn: Binding(
                    get: { viewModel.filters.includePhotos },
                    set: { viewModel.setIncludePhotos($0) }
                ))
                .disabled(!viewModel.hasPhotoItems)

                Toggle("GPS logs", isOn: Binding(
                    get: { viewModel.filters.includeGPS },
                    set: { viewModel.setIncludeGPS($0) }
                ))
                .disabled(!viewModel.hasGPSItems)
            }
            .font(.caption)

            if !viewModel.scanSummary.hasScan {
                Text("Scan a source to choose file types.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var cardSelectionControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Footage to Download")
                .font(.headline)
            Text("Select what to copy from this card.")
                .font(.caption)
                .foregroundStyle(.secondary)
            fileTypeToggles
            checkboxGrid(
                title: "Recording Types",
                values: viewModel.availableModes,
                selected: $viewModel.filters.selectedModes,
                display: { ClipItem.displayLabel(for: $0) },
                onChange: { viewModel.rebuildPlan() }
            )
            if viewModel.shouldShowChannelFilter {
                checkboxGrid(
                    title: "Channels",
                    values: viewModel.availableChannels,
                    selected: $viewModel.filters.selectedChannels,
                    display: { ClipItem.displayLabel(for: $0) },
                    onChange: { viewModel.rebuildPlan() }
                )
            }
        }
    }

    private var resultsSection: some View {
        Group {
            if !viewModel.copyResults.isEmpty {
                GroupBox("Last Run") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(viewModel.lastRunSummaryLine)
                                .font(.callout)
                            Spacer()
                            if viewModel.failedResultCount > 0 {
                                Button {
                                    viewModel.retryFailedItems()
                                } label: {
                                    Label("Retry Failed", systemImage: "arrow.clockwise")
                                }
                                .disabled(viewModel.copyProgress.isRunning)
                            }
                        }
                        if let outputPath = viewModel.lastOutputDirectory?.path {
                            Text("Saved to \(outputPath)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Divider()
                        ForEach(viewModel.copyResults.prefix(10)) { item in
                            HStack {
                                Text(item.displayFilename).lineLimit(1)
                                Spacer()
                                Text(resultLabel(for: item))
                                    .foregroundStyle(item.status == .failed ? .red : .secondary)
                            }
                        }
                        if viewModel.copyResults.count > 10 {
                            Text("and \(viewModel.copyResults.count - 10) more files")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !viewModel.supportFileResults.isEmpty {
                            Divider()
                            Text("\(viewModel.supportFileResults.count) settings/log files processed")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    private func resultLabel(for item: CopyPlanItem) -> String {
        if item.status == .skipped {
            return "already in destination"
        }
        return item.status.rawValue
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if viewModel.copyProgress.isRunning || viewModel.copyProgress.totalFiles > 0 {
                ProgressView(value: viewModel.copyProgress.fraction)
                    .progressViewStyle(.linear)
                    .transaction { transaction in
                        transaction.animation = nil
                    }
            }
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(viewModel.copyPlan?.selectedFileCount ?? 0) files · \(viewModel.copyPlan?.selectedBytes.formattedBytes ?? "0 bytes")")
                        .font(.headline.monospacedDigit())
                    if !viewModel.selectedQueueItemIDs.isEmpty {
                        Text("\(viewModel.selectedQueueItemIDs.count) selected for download")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if viewModel.copyProgress.isRunning || viewModel.copyProgress.totalFiles > 0 {
                        FlowLayout(spacing: 8) {
                            Text(viewModel.copyProgress.percentText)
                                .monospacedDigit()
                            Text(viewModel.copyProgress.filesText)
                            if !viewModel.copyProgress.speedText.isEmpty {
                                Text(viewModel.copyProgress.speedText)
                                    .monospacedDigit()
                            }
                            if !viewModel.copyProgress.estimatedRemainingText.isEmpty {
                                Text(viewModel.copyProgress.estimatedRemainingText)
                                    .monospacedDigit()
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Text(viewModel.copyProgress.currentFile)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    viewModel.openOutputDirectory()
                } label: {
                    Label("Open Folder", systemImage: "folder.fill")
                }
                .disabled(viewModel.destinationURL == nil)

                if viewModel.copyProgress.isRunning {
                    Button {
                        viewModel.cancelCopy()
                    } label: {
                        Label("Stop Downloading", systemImage: "stop.circle")
                            .frame(minWidth: 140)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        viewModel.startCopy()
                    } label: {
                        Label(downloadButtonTitle, systemImage: "arrow.down.doc")
                            .frame(minWidth: 140)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.isCreatingMulticam || viewModel.destinationURL == nil || (viewModel.copyPlan?.items.isEmpty ?? true))
                }
            }
        }
        .padding()
        .background(.bar)
    }

    private var downloadButtonTitle: String {
        if viewModel.destinationURL == nil {
            return "Choose Folder First"
        }
        if viewModel.selectedQueueItemIDs.isEmpty {
            return "Download Footage"
        }
        return "Download Selected"
    }

    private func confidenceColor(_ confidence: DetectionConfidence) -> Color {
        switch confidence {
        case .high: return .green
        case .medium: return .orange
        case .low: return .yellow
        case .none: return .secondary
        }
    }
}

struct FeedbackSheet: View {
    @ObservedObject var viewModel: TransferViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var kind: FeedbackKind = .bug
    @State private var message = ""
    @State private var contact = ""
    @State private var includeScan = false
    @State private var scanPreview: FeedbackScanSnapshot?
    @State private var previewScanRevision = -1
    @State private var isPreparingScan = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Submit Feedback")
                    .font(.title2.bold())
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
            }

            Picker("Type", selection: $kind) {
                // Card Learning needs a reviewed scan and has its own window.
                ForEach(FeedbackKind.allCases.filter { $0 != .training }, id: \.self) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .pickerStyle(.segmented)

            TextEditor(text: $message)
                .font(.body)
                .frame(minHeight: 150)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.25))
                }

            TextField("Contact email or handle (optional)", text: $contact)
                .textFieldStyle(.roundedBorder)

            Toggle("Include private card-scan evidence", isOn: $includeScan)
                .disabled(!viewModel.scanSummary.hasScan)
                .onChange(of: includeScan) { _, included in
                    scanPreview = nil
                    isPreparingScan = included
                }
            if includeScan, isPreparingScan { ScanSummaryPreparationRow() }
            if includeScan, let scanPreview { PrivateEvidenceReview(snapshot: scanPreview) }

            Text("Optional private scan evidence includes original video/photo filenames (which can contain recording dates), relative camera folders, linked measurements, file protection flags, and extracted camera/component model and firmware observations with source/line coverage. Log observations may be historical; raw logs are not sent. Review before submitting. Source names and personal paths are excluded.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if viewModel.scanSummary.hasScan {
                HStack(spacing: 14) {
                    Label("\(viewModel.scanSummary.scannedFiles) scanned", systemImage: "doc")
                    Label("\(viewModel.scanSummary.copyableItems) downloadable", systemImage: "checkmark.circle")
                    Label(viewModel.selectedProfile?.displayName ?? "No profile selected", systemImage: "camera")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Link("Privacy Policy", destination: AppLinks.privacyPolicyURL)
                .font(.caption)

            if !viewModel.feedbackMessage.isEmpty {
                Text(viewModel.feedbackMessage)
                    .font(.caption)
                    .foregroundStyle(viewModel.feedbackMessage.contains("failed") ? .red : .secondary)
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                Button {
                    viewModel.submitFeedback(
                        kind: kind,
                        message: message,
                        contact: contact,
                        includeScan: includeScan,
                        scanSnapshot: scanPreview,
                        scanRevisionAtPreview: previewScanRevision
                    )
                } label: {
                    Label(viewModel.isSubmittingFeedback ? "Submitting" : "Submit", systemImage: "paperplane")
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isSubmittingFeedback || (includeScan && isPreparingScan) || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 560)
        .onAppear {
            includeScan = false
            viewModel.feedbackMessage = ""
        }
        .task(id: includeScan) {
            guard includeScan else { return }
            let revision = viewModel.scanRevision
            let preview = await viewModel.prepareFeedbackScanSnapshot()
            guard !Task.isCancelled else { return }
            scanPreview = preview
            previewScanRevision = revision
            isPreparingScan = false
        }
    }
}

private struct ScanSummaryPreparationRow: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Preparing scan summary...")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct CardLearningSheet: View {
    @ObservedObject var viewModel: TransferViewModel
    var selectedBrand: String?
    var selectedCatalogModel: CameraModelChoice?
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var manufacturer = ""
    @State private var model = ""
    @State private var channelSelection = LearningChannelSelection()
    private var selectedChannelCount: Int { channelSelection.count }
    @State private var channelDescription = ""
    @State private var notes = ""
    @State private var contact = ""
    @State private var scanPreview: FeedbackScanSnapshot?
    @State private var previewScanRevision = -1
    @State private var isPreparingScan = true

    private var canSubmit: Bool {
        !viewModel.isScanning && viewModel.scanSummary.hasScan &&
            !isPreparingScan && scanPreview != nil && previewScanRevision == viewModel.scanRevision &&
            !manufacturer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !viewModel.isSubmittingFeedback
    }

    private var channelSetup: String {
        channelSelection.reportSetup(description: channelDescription, placeholder: channelPlaceholder)
    }

    private var channelPlaceholder: String {
        let inferred = viewModel.inferredLearningChannelSetup
        if inferred.count == selectedChannelCount, !inferred.description.isEmpty {
            return inferred.description
        }
        return viewModel.defaultLearningChannelDescription(for: selectedChannelCount)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Improve Camera Support")
                    .font(.title2.bold())
                Spacer()
                Button {
                    close()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
            }

            if !viewModel.isScanning && viewModel.scanSummary.hasScan {
                HStack(spacing: 14) {
                    Label("Card scan ready", systemImage: "checkmark.circle")
                    Label(viewModel.selectedProfile?.displayName ?? "No profile match", systemImage: "camera")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Text(viewModel.isScanning ? "Scanning card; wait for completion before submitting." : "Scan the card first, then submit the learning package.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("Use this for a new camera, or for a known camera with a setup we have not seen yet, like different channels, parking modes, resolution options, or bitrate settings.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                TextField("Manufacturer", text: $manufacturer)
                    .textFieldStyle(.roundedBorder)
                TextField("Model", text: $model)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Observed video channels (editable)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Suggestions use observed video roles, not connected-camera counts. Partial cards and multiplexed video may need correction.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 10) {
                    Picker("Camera channels", selection: Binding(get: { selectedChannelCount }, set: { channelSelection.choose($0) })) {
                        Text("Unknown").tag(0)
                        ForEach(1...4, id: \.self) { count in
                            Text("\(count)CH").tag(count)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("Camera channels")
                    .frame(width: 220, alignment: .leading)

                    TextField(channelPlaceholder, text: $channelDescription)
                        .textFieldStyle(.roundedBorder)
                }
                Text("Choose the number of camera views, then describe them however the camera uses them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Examples: front / rear, front / interior / telephoto, front / interior / rear / telephoto, 360 interior.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Anything else we should know? (optional)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $notes)
                        .font(.body)
                        .frame(minHeight: 92)
                    if notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Examples: parking mode is enabled, one camera is disconnected, or the camera clock is wrong.")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.25))
                }
            }

            TextField("Contact email or handle (optional)", text: $contact)
                .textFieldStyle(.roundedBorder)

            Text("Submitting approves this private learning package: original video/photo filenames (including any recording dates), relative camera folders, linked per-file measurements, protection flags, and extracted camera/component model and firmware observations with source/line coverage. These may be historical and do not replace owner firmware settings. Review below before submitting. No raw logs, media, host paths, GPS traces, serial numbers, Wi-Fi details or device IDs are uploaded.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !viewModel.isScanning && viewModel.scanSummary.hasScan {
                if isPreparingScan {
                    ScanSummaryPreparationRow()
                } else if scanPreview == nil {
                    Text("Card scan is incomplete or has changed. Finish scanning and reopen this window.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let scanPreview {
                if viewModel.eligibleClips.contains(where: \.isVideo) &&
                    !scanPreview.videoSpecSummaries.contains(where: { $0.sampleBitrateMin != nil }) {
                    Label("No video bitrate was measured. This package contains structural evidence only, not measured bitrate evidence.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                DisclosureGroup("Review privacy-safe scan summary") {
                    ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("\(scanPreview.scannedFiles) files counted · \(scanPreview.copyableItems) downloadable · \(scanPreview.excludedItems) excluded")
                        learningPreviewRow("Channels", counts: scanPreview.channelCounts)
                        learningPreviewRow("Recording modes", counts: scanPreview.displayModeCounts)
                        if !scanPreview.videoSpecSummaries.isEmpty {
                            Text("Measured video groups")
                                .fontWeight(.semibold)
                            Text("Ranges reflect sampled clips in each folder/mode/channel, not one setting for the whole card. Label each test in notes if modes share a folder.")
                                .foregroundStyle(.secondary)
                            ForEach(Array(scanPreview.videoSpecSummaries.enumerated()), id: \.offset) { _, summary in
                                Text(learningVideoSummary(summary))
                            }
                        }
                        if !scanPreview.settingSnapshots.isEmpty {
                            Text("\(scanPreview.settingSnapshots.count) allowlisted model/settings summary item(s)")
                        }
                        if let counts = scanPreview.evidenceCounts {
                            Text("Media inventoried: \(counts.inventoriedMedia); identities retained: \(counts.retainedIdentities), omitted: \(counts.omittedIdentities). Videos inventoried: \(counts.inventoriedVideos), measured: \(counts.measuredVideos); pairs retained: \(counts.retainedMeasurements), omitted/unmeasured: \(counts.omittedMeasurements).")
                        }
                        CardLearningStructurePreview(directories: scanPreview.directorySummaries, files: scanPreview.mediaFileSamples)
                        PrivateEvidenceReview(snapshot: scanPreview)
                    }
                    .font(.caption)
                    .padding(.top, 6)
                    }
                    .frame(maxHeight: 300)
                }
            }

            Link("Privacy Policy", destination: AppLinks.privacyPolicyURL)
                .font(.caption)

            if !viewModel.feedbackMessage.isEmpty {
                Text(viewModel.feedbackMessage)
                    .font(.caption)
                    .foregroundStyle(viewModel.feedbackMessage.contains("failed") ? .red : .secondary)
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    close()
                }
                Button {
                    submitLearningPackage()
                } label: {
                    Label(viewModel.isSubmittingFeedback ? "Submitting" : "Submit Learning Package", systemImage: "paperplane")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
            }
        }
        .padding(24)
        .frame(width: 620)
        .onAppear {
            viewModel.feedbackMessage = ""
            prefillIdentityFromScanIfNeeded()
        }
        .task {
            isPreparingScan = true
            let revision = viewModel.scanRevision
            let preview = await viewModel.prepareFeedbackScanSnapshot()
            guard !Task.isCancelled else { return }
            scanPreview = preview
            previewScanRevision = revision
            isPreparingScan = false
            // The video metadata read above can show that one file holds several
            // tracks, which rules out a channel suggestion, so suggest only now.
            if preview != nil { channelSelection.prefill(viewModel.inferredLearningChannelSetup.count) }
        }
    }

    @ViewBuilder
    private func learningPreviewRow(_ label: String, counts: [String: Int]) -> some View {
        if !counts.isEmpty {
            Text("\(label): \(counts.keys.sorted().map { "\($0) \(counts[$0, default: 0])" }.joined(separator: ", "))")
        }
    }

    private func learningVideoSummary(_ summary: FeedbackVideoSpecSummary) -> String {
        var parts = [summary.displayMode, summary.channel]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        parts.append(contentsOf: summary.sampleCodecs)
        parts.append(contentsOf: summary.sampleResolutions)
        if !summary.sampleFrameRates.isEmpty {
            parts.append(summary.sampleFrameRates.map { String(format: "%.1f FPS", $0) }.joined(separator: "/"))
        }
        if let minimum = summary.sampleBitrateMin, let maximum = summary.sampleBitrateMax {
            parts.append(minimum == maximum
                ? learningBitrate(minimum)
                : "\(learningBitrate(minimum))–\(learningBitrate(maximum))")
        }
        return parts.isEmpty ? "\(summary.fileCount) video file(s)" : parts.joined(separator: " · ")
    }

    private func learningBitrate(_ bitsPerSecond: Int) -> String {
        String(format: "%.1f Mbps", Double(bitsPerSecond) / 1_000_000)
    }

    private func prefillIdentityFromScanIfNeeded() {
        if viewModel.selectedProfile?.id == DashcamProfile.genericNewDashcam.id {
            if let selectedCatalogModel {
                if manufacturer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    manufacturer = selectedCatalogModel.brand
                }
                if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    model = selectedCatalogModel.model
                }
                return
            }
            if let identity = viewModel.inferredLearningCameraIdentity {
                if manufacturer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    manufacturer = identity.manufacturer
                }
                if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    model = identity.model
                }
                return
            }
            if manufacturer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let selectedBrand,
               selectedBrand != DashcamProfile.genericNewDashcam.displayManufacturer {
                manufacturer = selectedBrand
            }
            return
        }

        guard let profile = viewModel.selectedProfile else { return }

        if manufacturer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            manufacturer = profile.manufacturer
        }
        if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model = profile.model
        }
    }

    private func close() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    private func submitLearningPackage() {
        guard canSubmit else {
            viewModel.feedbackMessage = "Card scan is incomplete or has changed. Finish scanning and reopen this window."
            return
        }
        let training = CardTrainingDetails(
            manufacturer: manufacturer.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            channelSetup: channelSetup,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let message = [
            "Camera: \(training.manufacturer) \(training.model)",
            "Camera channels: \(training.channelSetup)",
            learningScanSummary(),
            training.notes.isEmpty ? "" : "User notes: \(training.notes)"
        ]
        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        .joined(separator: "\n")

        viewModel.submitFeedback(
            kind: .training,
            message: message,
            contact: contact,
            includeScan: true,
            scanSnapshot: scanPreview,
            scanRevisionAtPreview: previewScanRevision,
            training: training,
            successMessage: "Learning package submitted successfully.",
            onSuccess: {
                close()
            }
        )
    }

    private func learningScanSummary() -> String {
        guard viewModel.scanSummary.hasScan else {
            return "App scan: No card scan available"
        }

        let selectedName = viewModel.selectedProfile?.displayName ?? "No profile selected"
        let selectedID = viewModel.selectedProfile?.id ?? "none"
        guard let topCandidate = viewModel.detectionCandidates.first else {
            return "App scan: \(selectedName) (\(selectedID)); no profile candidates"
        }

        let topLine = "top candidate \(topCandidate.profile.displayName), \(topCandidate.confidence.rawValue), score \(topCandidate.score)"
        if selectedID == DashcamProfile.genericNewDashcam.id {
            return "App scan: New/unrecognized card; rejected \(topLine)"
        }

        return "App scan: \(selectedName) (\(selectedID)); \(topLine)"
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 0
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if maxWidth > 0, currentX > 0, currentX + size.width > maxWidth {
                currentY += lineHeight + spacing
                currentX = 0
                lineHeight = 0
            }
            totalWidth = max(totalWidth, currentX + size.width)
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }

        return CGSize(width: maxWidth > 0 ? maxWidth : totalWidth, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX, currentX + size.width > bounds.maxX {
                currentY += lineHeight + spacing
                currentX = bounds.minX
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
