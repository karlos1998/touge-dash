import AVFoundation
import AVKit
import PhotosUI
import SwiftData
import SwiftUI

private enum GalleryVideoImportStage: Equatable {
    case retrieving(Double?)
    case inspecting
    case copying(Double)
    case saving

    var step: Int {
        switch self {
        case .retrieving: 1
        case .inspecting: 2
        case .copying: 3
        case .saving: 4
        }
    }

    var title: String {
        switch self {
        case .retrieving: localized("Pobieranie filmu ze Zdjęć…")
        case .inspecting: localized("Analizowanie filmu…")
        case .copying: localized("Tworzenie lokalnej kopii roboczej…")
        case .saving: localized("Zapisywanie projektu…")
        }
    }

    var systemImage: String {
        switch self {
        case .retrieving: "icloud.and.arrow.down.fill"
        case .inspecting: "waveform.badge.magnifyingglass"
        case .copying: "internaldrive.fill"
        case .saving: "checkmark.circle.fill"
        }
    }

    var detail: String {
        switch self {
        case .retrieving:
            localized("Jeśli film znajduje się w iCloud, czas zależy od połączenia z internetem.")
        case .inspecting:
            localized("Odczytywanie czasu, obrazu i dźwięku.")
        case .copying:
            localized("Film jest kopiowany do lokalnej przestrzeni Touge Dash.")
        case .saving:
            localized("Przygotowywanie projektu do edycji.")
        }
    }

    var fraction: Double? {
        switch self {
        case .retrieving(let fraction): fraction
        case .copying(let fraction): fraction
        case .inspecting, .saving: nil
        }
    }
}

struct DriveVideoHistorySection: View {
    @Environment(\.modelContext) private var modelContext
    let session: DriveSession
    let recordings: [DriveVideoRecording]
    let samples: [TelemetryHistorySample]
    @Binding var selectedTime: Date?
    @ObservedObject var overlayStore: VideoOverlayTemplateStore
    let onDelete: (DriveVideoRecording) -> Void

    @State private var selectedRecordingID: UUID?
    @State private var showsOverlayPreview = true
    @State private var showingOverlayManager = false
    @State private var exportRecording: DriveVideoRecording?
    @State private var showingDeleteConfirmation = false
    @State private var recordingPendingDeletion: DriveVideoRecording?
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isImportingVideo = false
    @State private var importStage: GalleryVideoImportStage = .retrieving(nil)
    @State private var importError: String?
    @State private var showingSeventyMaiImport = false
    @State private var importedSeventyMaiRecording: DriveVideoRecording?

    private var capturedRecordings: [DriveVideoRecording] {
        recordings
            .filter { $0.sourceKind == .camera }
            .sorted { $0.startedAt < $1.startedAt }
    }

    private var externalProjects: [DriveVideoRecording] {
        recordings
            .filter { $0.sourceKind != .camera }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private var selectedRecording: DriveVideoRecording? {
        let requestedID = selectedRecordingID ?? capturedRecordings.first?.id
        return capturedRecordings.first { $0.id == requestedID } ?? capturedRecordings.first
    }

    private var selectedSample: TelemetryHistorySample? {
        guard let selectedTime else { return samples.first }
        return samples.videoNearest(to: selectedTime)
    }

    private var selectedOverlay: VideoOverlayTemplate {
        selectedRecording?.editorDraft?.overlay ?? overlayStore.template(id: selectedRecording?.preferredOverlayTemplateID)
    }

    var body: some View {
        VStack(spacing: 14) {
            capturedVideosSection
            externalProjectsSection
        }
            .onAppear {
                if selectedRecordingID == nil {
                    selectedRecordingID = capturedRecordings.first?.id
                }
            }
            .onChange(of: capturedRecordings.map(\.id)) { _, ids in
                if let selectedRecordingID, ids.contains(selectedRecordingID) { return }
                self.selectedRecordingID = capturedRecordings.first?.id
            }
            .sheet(isPresented: $showingOverlayManager) {
                VideoOverlayTemplateManagerView(store: overlayStore)
            }
            .sheet(item: $exportRecording) { recording in
                DriveVideoExportSheet(
                    session: session,
                    recording: recording,
                    samples: samples,
                    sample: selectedSample,
                    overlayStore: overlayStore
                )
            }
            .sheet(isPresented: $showingSeventyMaiImport, onDismiss: openImportedSeventyMaiRecording) {
                SeventyMaiImportView(session: session) { prepared in
                    saveSeventyMaiImport(prepared)
                }
            }
            .alert(localized("Nie udało się dodać filmu"), isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )) {
                Button(localized("OK"), role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
            .onChange(of: selectedPhotoItem) { _, item in
                guard let item else { return }
                Task { await importVideo(from: item) }
            }
            .confirmationDialog(deletionTitle, isPresented: $showingDeleteConfirmation) {
                if let recording = recordingPendingDeletion {
                    Button(deletionActionTitle, role: .destructive) {
                        onDelete(recording)
                        recordingPendingDeletion = nil
                    }
                }
                Button(localized("Anuluj"), role: .cancel) { recordingPendingDeletion = nil }
            } message: {
                Text(deletionMessage)
            }
    }

    private var capturedVideosSection: some View {
        sectionPanel(accent: .tougeCyan) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(localized("NAGRANIA Z APLIKACJI"), systemImage: "video.fill")
                        .font(.system(size: 11, weight: .black))
                        .tracking(1.1)
                        .foregroundStyle(Color.tougeCyan)
                    Text(localized("Kamera Touge Dash · automatyczna synchronizacja z przejazdem"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if capturedRecordings.count > 1 {
                    Menu {
                        ForEach(Array(capturedRecordings.enumerated()), id: \.element.id) { index, recording in
                            Button {
                                selectedRecordingID = recording.id
                                selectedTime = recording.startedAt
                            } label: {
                                Label(
                                    clipTitle(recording, at: index),
                                    systemImage: recording.id == selectedRecording?.id ? "checkmark" : "video"
                                )
                            }
                        }
                    } label: {
                        Label(
                            String(format: localized("Klipy: %d"), capturedRecordings.count),
                            systemImage: "rectangle.stack.fill"
                        )
                        .font(.caption.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.tougeCyan)
                }
            }

            if let recording = selectedRecording {
                DriveVideoSynchronizedPlayer(
                    session: session,
                    recording: recording,
                    selectedTime: $selectedTime,
                    overlay: showsOverlayPreview ? selectedOverlay : nil,
                    selectedSample: selectedSample,
                    samples: samples
                )
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                }

                metadata(for: recording)

                HStack(spacing: 9) {
                    Toggle(isOn: $showsOverlayPreview) {
                        Label(localized("Podgląd HUD"), systemImage: "rectangle.inset.filled.and.person.filled")
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.bordered)
                    .tint(.tougeCyan)

                    Menu {
                        ForEach(overlayStore.templates) { template in
                            Button {
                                selectOverlay(template, for: recording)
                            } label: {
                                Label(
                                    template.name,
                                    systemImage: template.id == selectedOverlay.id ? "checkmark.circle.fill" : "circle"
                                )
                            }
                        }
                        Divider()
                        Button {
                            showingOverlayManager = true
                        } label: {
                            Label(localized("Edytuj szablony nakładek"), systemImage: "slider.horizontal.3")
                        }
                    } label: {
                        Label(selectedOverlay.name, systemImage: "square.3.layers.3d")
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Menu {
                        Button {
                            exportRecording = recording
                        } label: {
                            Label(localized("Eksportuj do Zdjęć"), systemImage: "square.and.arrow.up")
                        }
                        Button(role: .destructive) {
                            recordingPendingDeletion = recording
                            showingDeleteConfirmation = true
                        } label: {
                            Label(localized("Usuń lokalny film"), systemImage: "trash")
                        }
                    } label: {
                        Label(localized("Film"), systemImage: "ellipsis.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.tougeCyan)
                }
                .font(.caption.weight(.bold))
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "video.slash")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(localized("Brak nagrania z kamery Touge Dash"))
                            .font(.subheadline.weight(.bold))
                        Text(localized("Ten przejazd zachował telemetrię, ale nagrywanie w aplikacji nie było aktywne."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(14)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    private var externalProjectsSection: some View {
        sectionPanel(accent: .tougeMint) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(localized("MONTAŻ Z WŁASNEGO FILMU"), systemImage: "film.stack")
                        .font(.system(size: 11, weight: .black))
                        .tracking(1.1)
                        .foregroundStyle(Color.tougeMint)
                    Text(localized("Osobne projekty · ręczne dopasowanie telemetrii"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button {
                        showingSeventyMaiImport = true
                    } label: {
                        Label(localized("Kamera 70mai"), systemImage: "car.side.front.open")
                    }
                    PhotosPicker(selection: $selectedPhotoItem, matching: .videos, preferredItemEncoding: .current) {
                        Label(localized("Film z biblioteki"), systemImage: "photo.on.rectangle")
                    }
                } label: {
                    Label(localized("Dodaj film"), systemImage: "plus")
                        .font(.caption.weight(.black))
                }
                .buttonStyle(.borderedProminent)
                .tint(.tougeMint)
                .disabled(isImportingVideo)
            }

            if isImportingVideo {
                importProgressCard
            } else if externalProjects.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.title2)
                        .foregroundStyle(Color.tougeMint)
                    Text(localized("Nie masz jeszcze montażu dla tego przejazdu"))
                        .font(.subheadline.weight(.bold))
                    Text(localized("Wybierz film z galerii, wskaż odpowiadający mu fragment danych i wyeksportuj gotową kopię z HUD-em."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(18)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
            } else {
                VStack(spacing: 9) {
                    ForEach(Array(externalProjects.enumerated()), id: \.element.id) { index, project in
                        externalProjectRow(project, index: externalProjects.count - index)
                    }
                }
            }

            Label(
                localized("Touge Dash zapisuje lokalną kopię roboczą filmu, aby projekt pozostał dostępny do edycji. Nie jest ona częścią nagrania przejazdu ani nie trafia do chmury."),
                systemImage: "internaldrive"
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private var importProgressCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Image(systemName: importStage.systemImage)
                    .foregroundStyle(Color.tougeMint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(importStage.title)
                        .font(.caption.weight(.black))
                    Text(String(format: localized("Etap %d z 4"), importStage.step))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let fraction = importStage.fraction {
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.caption.monospacedDigit().weight(.black))
                        .foregroundStyle(Color.tougeMint)
                } else {
                    ProgressView()
                        .tint(.tougeMint)
                }
            }

            if let fraction = importStage.fraction {
                ProgressView(value: fraction, total: 1)
                    .tint(.tougeMint)
            }

            Text(importStage.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    private func externalProjectRow(_ project: DriveVideoRecording, index: Int) -> some View {
        let alignment = DriveVideoTimelineAlignment(recording: project, session: session)
        return HStack(spacing: 12) {
            Image(systemName: project.sourceKind == .dashCamera ? "car.side.front.open" : "film.fill")
                .font(.title3)
                .foregroundStyle(Color.tougeMint)
                .frame(width: 42, height: 42)
                .background(Color.tougeMint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 3) {
                Text(project.sourceKind == .dashCamera
                    ? (project.sourceDisplayName ?? localized("Kamera 70mai"))
                    : String(format: localized("Montaż %d"), index))
                    .font(.subheadline.weight(.black))
                Text("\(project.duration.videoDurationText) · \(DriveVideoFileStore.formattedSize(project.fileSizeBytes))")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                Text(String(
                    format: localized("Dane przejazdu %@–%@"),
                    alignment.telemetryStartSeconds.videoPreciseDurationText,
                    alignment.telemetryEndSeconds.videoPreciseDurationText
                ))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Color.tougeCyan)
            }

            Spacer(minLength: 4)

            Button {
                exportRecording = project
            } label: {
                Text(localized("Edytuj"))
                    .font(.caption.weight(.black))
            }
            .buttonStyle(.borderedProminent)
            .tint(.tougeMint)
            .accessibilityIdentifier("video-open-editor")

            Menu {
                Button(role: .destructive) {
                    recordingPendingDeletion = project
                    showingDeleteConfirmation = true
                } label: {
                    Label(localized("Usuń projekt i kopię lokalną"), systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .buttonStyle(.bordered)
        }
        .padding(12)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
    }

    private func sectionPanel<Content: View>(
        accent: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .padding(16)
            .background {
                RoundedRectangle(cornerRadius: 18)
                    .fill(Color.primary.opacity(0.065))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18)
                            .stroke(accent.opacity(0.24), lineWidth: 1)
                    }
            }
    }

    private var deletionTitle: String {
        recordingPendingDeletion?.sourceKind != .camera
            ? localized("Usunąć projekt montażowy?")
            : localized("Usunąć nagranie z urządzenia?")
    }

    private var deletionMessage: String {
        recordingPendingDeletion?.sourceKind != .camera
            ? localized("Lokalna kopia robocza zostanie usunięta. Oryginał w galerii lub na kamerze i dane przejazdu pozostaną bez zmian.")
            : localized("Tej operacji nie można cofnąć. Dane i wykresy przejazdu pozostaną zapisane.")
    }

    private var deletionActionTitle: String {
        recordingPendingDeletion?.sourceKind != .camera
            ? localized("Usuń projekt")
            : localized("Usuń film")
    }

    @MainActor
    private func saveSeventyMaiImport(_ prepared: PreparedSeventyMaiImport) {
        let recording = DriveVideoRecording(
            sessionID: session.id,
            fileName: prepared.fileName,
            startedAt: prepared.startedAt,
            endedAt: prepared.startedAt.addingTimeInterval(prepared.metadata.duration),
            duration: prepared.metadata.duration,
            fileSizeBytes: prepared.fileSizeBytes,
            pixelWidth: prepared.metadata.width,
            pixelHeight: prepared.metadata.height,
            framesPerSecond: prepared.metadata.framesPerSecond,
            cameraName: prepared.displayName,
            hasAudio: prepared.metadata.hasAudio,
            preferredOverlayTemplateID: overlayStore.selectedTemplateID,
            sourceKind: .dashCamera,
            sourceDisplayName: prepared.displayName,
            videoTrimStartSeconds: 0,
            telemetryTrimStartSeconds: prepared.telemetryTrimStartSeconds,
            exportDurationSeconds: prepared.exportDurationSeconds
        )
        modelContext.insert(recording)
        do {
            try modelContext.save()
            importedSeventyMaiRecording = recording
        } catch {
            modelContext.delete(recording)
            if let directory = try? DriveVideoFileStore.directoryURL() {
                try? FileManager.default.removeItem(at: directory.appending(path: prepared.fileName))
            }
            importError = error.localizedDescription
        }
    }

    @MainActor
    private func openImportedSeventyMaiRecording() {
        guard let recording = importedSeventyMaiRecording else { return }
        importedSeventyMaiRecording = nil
        exportRecording = recording
    }

    @MainActor
    private func importVideo(from item: PhotosPickerItem) async {
        guard !isImportingVideo else { return }
        isImportingVideo = true
        importStage = .retrieving(nil)
        var copiedFileName: String?
        var insertedRecording: DriveVideoRecording?
        defer {
            isImportingVideo = false
            selectedPhotoItem = nil
        }
        do {
            let transfer = try await loadVideoTransfer(from: item)
            let prepared = try await DriveVideoImportService.prepare(from: transfer) { stage in
                switch stage {
                case .inspecting:
                    importStage = .inspecting
                case .copying(let fraction):
                    importStage = .copying(fraction)
                }
            }
            copiedFileName = prepared.fileName
            importStage = .saving
            let recording = DriveVideoRecording(
                sessionID: session.id,
                fileName: prepared.fileName,
                startedAt: session.startedAt,
                endedAt: session.startedAt.addingTimeInterval(prepared.metadata.duration),
                duration: prepared.metadata.duration,
                fileSizeBytes: prepared.fileSizeBytes,
                pixelWidth: prepared.metadata.width,
                pixelHeight: prepared.metadata.height,
                framesPerSecond: prepared.metadata.framesPerSecond,
                cameraName: DriveVideoSourceKind.photoLibrary.title,
                hasAudio: prepared.metadata.hasAudio,
                preferredOverlayTemplateID: overlayStore.selectedTemplateID,
                sourceKind: .photoLibrary,
                sourceDisplayName: prepared.displayName,
                telemetryTrimStartSeconds: 0
            )
            insertedRecording = recording
            modelContext.insert(recording)
            try modelContext.save()
            copiedFileName = nil
            exportRecording = recording
        } catch {
            if let copiedFileName,
               let directory = try? DriveVideoFileStore.directoryURL() {
                try? FileManager.default.removeItem(at: directory.appending(path: copiedFileName))
            }
            if let insertedRecording { modelContext.delete(insertedRecording) }
            importError = error.localizedDescription
        }
    }

    @MainActor
    private func loadVideoTransfer(from item: PhotosPickerItem) async throws -> DriveVideoTransfer {
        var monitorTask: Task<Void, Never>?
        defer { monitorTask?.cancel() }

        return try await withCheckedThrowingContinuation { continuation in
            let progress = item.loadTransferable(type: DriveVideoTransfer.self) { result in
                switch result {
                case .success(let transfer):
                    if let transfer {
                        continuation.resume(returning: transfer)
                    } else {
                        continuation.resume(throwing: DriveVideoImportError.unavailable)
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }

            let currentFraction: Double? = progress.totalUnitCount > 0
                ? min(1, max(0, progress.fractionCompleted))
                : nil
            importStage = .retrieving(currentFraction)
            monitorTask = Task { @MainActor in
                while !Task.isCancelled, !progress.isFinished {
                    let fraction: Double? = progress.totalUnitCount > 0
                        ? min(1, max(0, progress.fractionCompleted))
                        : nil
                    importStage = .retrieving(fraction)
                    try? await Task.sleep(for: .milliseconds(120))
                }
            }
        }
    }

    private func clipTitle(_ recording: DriveVideoRecording, at index: Int) -> String {
        let time = recording.startedAt.formatted(date: .omitted, time: .standard)
        return String(format: localized("Klip %d · %@"), index + 1, time)
    }

    private func selectOverlay(_ template: VideoOverlayTemplate, for recording: DriveVideoRecording) {
        overlayStore.select(template.id)
        recording.preferredOverlayTemplateID = template.id
        if var draft = recording.editorDraft {
            draft.overlay = template
            recording.editorDraft = draft
        }
        try? modelContext.save()
    }

    @ViewBuilder
    private func metadata(for recording: DriveVideoRecording) -> some View {
        let dimensions = recording.pixelWidth > 0 && recording.pixelHeight > 0
            ? "\(recording.pixelWidth)×\(recording.pixelHeight)"
            : localized("nieznana rozdzielczość")
        HStack(spacing: 8) {
            VideoMetadataPill(icon: "internaldrive", text: DriveVideoFileStore.formattedSize(recording.fileSizeBytes))
            VideoMetadataPill(icon: "rectangle.landscape", text: dimensions)
            VideoMetadataPill(icon: "clock", text: recording.duration.videoDurationText)
            VideoMetadataPill(icon: recording.hasAudio ? "speaker.wave.2.fill" : "speaker.slash.fill", text: recording.cameraName)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DriveVideoSynchronizedPlayer: View {
    let session: DriveSession
    let recording: DriveVideoRecording
    @Binding var selectedTime: Date?
    let overlay: VideoOverlayTemplate?
    let selectedSample: TelemetryHistorySample?
    let samples: [TelemetryHistorySample]

    @State private var player: AVPlayer?
    @State private var fileIsMissing = false
    @State private var lastPlayerTimestamp: Date?
    @State private var isFollowingPlayback = false

    private var alignment: DriveVideoTimelineAlignment {
        DriveVideoTimelineAlignment(recording: recording, session: session)
    }

    var body: some View {
        ZStack {
            Color.black
            if let player {
                VideoPlayer(player: player)
                if let overlay {
                    VideoTelemetryOverlayView(
                        template: overlay,
                        sample: selectedSample,
                        samples: samples,
                        routeTimestamp: selectedTime
                    )
                        .padding(5)
                }
            } else if fileIsMissing {
                ContentUnavailableView(
                    localized("Brak lokalnego filmu"),
                    systemImage: "video.slash",
                    description: Text(localized("Plik został usunięty poza aplikacją lub nie jest już dostępny."))
                )
            } else {
                ProgressView()
            }
        }
        .aspectRatio(playerAspectRatio, contentMode: .fit)
        .task(id: recording.id) {
            await prepareAndFollowPlayback()
        }
        .onDisappear { player?.pause() }
        .onChange(of: selectedTime) { _, newValue in
            guard !isFollowingPlayback, let newValue, let player else { return }
            let telemetrySeconds = newValue.timeIntervalSince(session.startedAt)
            let seconds = alignment.videoStartSeconds + telemetrySeconds - alignment.telemetryStartSeconds
            guard seconds >= alignment.videoStartSeconds - 0.15,
                  seconds <= alignment.videoEndSeconds + 0.15 else { return }
            let current = player.currentTime().seconds
            guard !current.isFinite || abs(current - seconds) > 0.28 else { return }
            player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    private var playerAspectRatio: CGFloat {
        guard recording.pixelWidth > 0, recording.pixelHeight > 0 else { return 16 / 9 }
        return CGFloat(recording.pixelWidth) / CGFloat(recording.pixelHeight)
    }

    @MainActor
    private func prepareAndFollowPlayback() async {
        player?.pause()
        player = nil
        fileIsMissing = false
        guard let url = try? DriveVideoFileStore.url(for: recording),
              FileManager.default.fileExists(atPath: url.path) else {
            fileIsMissing = true
            return
        }

        let newPlayer = AVPlayer(url: url)
        player = newPlayer
        let initialSeconds = selectedTime.map {
            alignment.videoStartSeconds + $0.timeIntervalSince(session.startedAt) - alignment.telemetryStartSeconds
        } ?? alignment.videoStartSeconds
        if initialSeconds >= 0, initialSeconds <= recording.duration {
            await newPlayer.seek(to: CMTime(seconds: initialSeconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }

        while !Task.isCancelled, player === newPlayer {
            let seconds = newPlayer.currentTime().seconds
            if seconds.isFinite, seconds > alignment.videoEndSeconds + 0.05 {
                newPlayer.pause()
                await newPlayer.seek(
                    to: CMTime(seconds: alignment.videoEndSeconds, preferredTimescale: 600),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero
                )
                continue
            }
            if seconds.isFinite,
               seconds >= alignment.videoStartSeconds,
               seconds <= alignment.videoEndSeconds + 0.15 {
                let telemetrySeconds = alignment.telemetryStartSeconds + seconds - alignment.videoStartSeconds
                let timestamp = session.startedAt.addingTimeInterval(telemetrySeconds)
                if lastPlayerTimestamp.map({ abs($0.timeIntervalSince(timestamp)) > 0.08 }) ?? true {
                    isFollowingPlayback = true
                    lastPlayerTimestamp = timestamp
                    selectedTime = timestamp
                    await Task.yield()
                    isFollowingPlayback = false
                }
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
    }
}

private struct VideoMetadataPill: View {
    let icon: String
    let text: String

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.055), in: Capsule())
    }
}

private struct DriveVideoExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    let session: DriveSession
    let recording: DriveVideoRecording
    let samples: [TelemetryHistorySample]
    let sample: TelemetryHistorySample?
    @ObservedObject var overlayStore: VideoOverlayTemplateStore
    private let timelineSpeedValues: [Double]

    @ObservedObject private var exporter = DriveVideoExporter.shared
    @State private var addsOverlay: Bool
    @State private var projectSaveError: String?
    @State private var showingOverlayManager = false
    @State private var alignment: DriveVideoTimelineAlignment
    @State private var overlayDraft: VideoOverlayTemplate
    @State private var selectedElementID: UUID?
    @State private var player: AVPlayer?
    @State private var fileIsMissing = false
    @State private var previewTelemetryTime: Date?
    @State private var previewRelativeSeconds = 0.0
    @State private var isPreviewPlaying = false
    @State private var playsSelectedExportRange = false
    @State private var showsAdvancedAlignment = false
    @State private var thumbnails: [CGImage] = []
    @State private var exportRangeThumbnails: [CGImage] = []
    @State private var exportRangeStart: Double
    @State private var exportRangeEnd: Double
    @State private var exportScrubPosition: VideoExportScrubPosition?
    @AppStorage("TougeDash.video.exportQuality") private var exportQuality = DriveVideoExportQuality.fastFullHD

    init(
        session: DriveSession,
        recording: DriveVideoRecording,
        samples: [TelemetryHistorySample],
        sample: TelemetryHistorySample?,
        overlayStore: VideoOverlayTemplateStore
    ) {
        self.session = session
        self.recording = recording
        self.samples = samples
        self.sample = sample
        self.overlayStore = overlayStore
        timelineSpeedValues = samples.videoTimelineValues(maxPoints: 480)
        let initialAlignment = DriveVideoTimelineAlignment(recording: recording, session: session)
        _alignment = State(initialValue: initialAlignment)
        let draft = recording.editorDraft
        _overlayDraft = State(initialValue: draft?.overlay ?? overlayStore.template(id: recording.preferredOverlayTemplateID))
        _addsOverlay = State(initialValue: draft?.showsOverlay ?? true)
        let end = min(max(draft?.rangeEnd ?? initialAlignment.duration, 0), initialAlignment.duration)
        let start = min(max(draft?.rangeStart ?? 0, 0), end)
        _exportRangeStart = State(initialValue: start)
        _exportRangeEnd = State(initialValue: end)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                if geometry.size.width > geometry.size.height * 1.4 {
                    HStack(alignment: .top, spacing: 0) {
                        editorStage(width: geometry.size.width * 0.54, height: geometry.size.height)
                        ScrollView { exportContent.padding(16) }
                    }
                } else {
                    VStack(spacing: 0) {
                        editorStage(width: max(0, geometry.size.width - 24), height: min(geometry.size.height * 0.42, 350))
                            .padding(.horizontal, 12)
                        ScrollView { exportContent.padding(16) }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    exportStatus
                    exportButton
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
            }
            .background(DashboardBackground())
            .navigationTitle(localized("Eksport filmu"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localized("Zamknij")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(localized("Zapisz projekt")) {
                        if saveProject() { dismiss() }
                    }
                    .disabled(exporter.state.isWorking)
                    .accessibilityIdentifier("video-save-project")
                }
            }
            .sheet(isPresented: $showingOverlayManager) {
                VideoOverlayTemplateManagerView(store: overlayStore)
            }
            .task(id: recording.id) {
                await preparePreview()
            }
            .task(id: alignment) {
                await loadExportRangeThumbnails()
            }
            .task(id: showsAdvancedAlignment) {
                guard showsAdvancedAlignment, thumbnails.isEmpty else { return }
                await loadTimelineThumbnails()
            }
            .onDisappear {
                player?.pause()
            }
            .alert(localized("Nie udało się zapisać projektu"), isPresented: Binding(
                get: { projectSaveError != nil },
                set: { if !$0 { projectSaveError = nil } }
            )) { } message: {
                Text(projectSaveError ?? "")
            }
            .onChange(of: alignment.duration) { previousDuration, newDuration in
                let selectedWholePreviousRange = exportRangeStart <= 0.001
                    && abs(exportRangeEnd - previousDuration) <= 0.05
                exportRangeStart = min(exportRangeStart, max(0, newDuration - minimumExportDuration))
                exportRangeEnd = selectedWholePreviousRange
                    ? newDuration
                    : min(max(exportRangeStart + minimumExportDuration, exportRangeEnd), newDuration)
                keepPreviewInsideExportRange()
            }
        }
    }

    private var exportContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            exportRangeSelector
            if addsOverlay, let selectedElementID,
               let widget = overlayDraft.elements.first(where: { $0.id == selectedElementID }) {
                selectedWidgetControls(widget)
            }
            synchronizationEditor
            exportOptions
            Text(localized("Oryginalny film pozostaje wyłącznie na tym urządzeniu. Eksport tworzy kopię w aplikacji Zdjęcia; Touge Dash nie wysyła nagrania na serwer."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func editorStage(width: CGFloat, height: CGFloat) -> some View {
        let previewWidth = min(width, height * exportAspectRatio)
        return exportPreview
            .frame(width: previewWidth, height: previewWidth / exportAspectRatio)
            .frame(width: width)
    }

    private var exportPreview: some View {
        ZStack {
            Color.black
            if let player {
                VideoEditorPlayerSurface(player: player)
                if addsOverlay {
                    EditableVideoTelemetryOverlayView(
                        template: $overlayDraft,
                        selectedElementID: $selectedElementID,
                        sample: previewSample,
                        samples: samples,
                        routeTimestamp: previewTelemetryTime
                    )
                }
            } else if fileIsMissing {
                ContentUnavailableView(localized("Brak lokalnego filmu"), systemImage: "video.slash")
            } else {
                ProgressView()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .stroke(selectedElementID == nil ? Color.white.opacity(0.12) : Color.tougeCyan.opacity(0.7), lineWidth: 1)
        }
        .overlay(alignment: .topTrailing) {
            if addsOverlay {
                Menu {
                    ForEach([DashboardMetric.speed, .rpm]) { metric in
                        Button {
                            addWidget(VideoOverlayElement(
                                metric: metric, slot: .bottomLeading, scale: .small, kind: .gauge,
                                landscapePosition: .init(x: metric == .speed ? 0.36 : 0.64, y: 0.50)
                            ))
                        } label: {
                            Label(metric.title, systemImage: VideoOverlayElementKind.gauge.icon)
                        }
                        .accessibilityIdentifier(metric == .speed ? "video-add-speed" : "video-add-rpm")
                    }
                    Button {
                        addTelemetryTimestampWidget()
                    } label: {
                        Label(VideoOverlayElementKind.telemetryTimestamp.title, systemImage: VideoOverlayElementKind.telemetryTimestamp.icon)
                    }
                    Divider()
                    ForEach(overlayStore.templates) { template in
                        Menu(template.name) {
                            ForEach(template.elements) { element in
                                Button {
                                    addWidget(element)
                                } label: {
                                    Label(widgetTitle(element), systemImage: element.kind.icon)
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.headline.weight(.black))
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(Color.tougeCyan.opacity(0.75), lineWidth: 1))
                }
                .accessibilityLabel(localized("Dodaj widget"))
                .accessibilityIdentifier("video-add-widget")
                .padding(9)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let exportScrubPosition {
                HStack(spacing: 7) {
                    Image(systemName: "viewfinder")
                    Text(exportScrubTitle(for: exportScrubPosition.edge))
                    Text(exportScrubPosition.relativeSeconds.videoPreciseDurationText)
                        .foregroundStyle(Color.tougeYellow)
                }
                .font(.caption.monospacedDigit().weight(.black))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(10)
            }
        }
    }

    private var exportAspectRatio: CGFloat {
        guard recording.pixelWidth > 0, recording.pixelHeight > 0 else { return 16 / 9 }
        return CGFloat(recording.pixelWidth) / CGFloat(recording.pixelHeight)
    }

    private func exportScrubTitle(for edge: VideoExportScrubPosition.Edge) -> String {
        switch edge {
        case .start: localized("Klatka początku")
        case .end: localized("Klatka końca")
        case .cursor: localized("Podgląd fragmentu")
        }
    }

    private func addWidget(_ source: VideoOverlayElement) {
        let widget = VideoOverlayElement(
            metric: source.metric,
            slot: source.slot,
            scale: source.scale,
            sizeMultiplier: source.sizeMultiplier,
            mapZoom: source.mapZoom,
            accent: source.accent,
            kind: source.kind,
            landscapePosition: source.landscapePosition,
            portraitPosition: source.portraitPosition
        )
        overlayDraft.elements.append(widget)
        selectedElementID = widget.id
    }

    private func addTelemetryTimestampWidget() {
        let widget = VideoOverlayElement(
            metric: .speed,
            slot: .topCenter,
            scale: .medium,
            accent: .cyan,
            kind: .telemetryTimestamp,
            landscapePosition: .init(x: 0.5, y: 0.11),
            portraitPosition: .init(x: 0.5, y: 0.1)
        )
        overlayDraft.elements.append(widget)
        selectedElementID = widget.id
    }

    private func widgetTitle(_ element: VideoOverlayElement) -> String {
        switch element.kind {
        case .telemetryTimestamp:
            element.kind.title
        case .routeMap, .routeMapCircular, .routeMapFollow, .routeMapLight, .routeMapLightCircular, .routeMapAmber:
            element.kind.title
        default:
            "\(element.kind.title) · \(element.metric.shortTitle)"
        }
    }

    private var exportOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(localized("Nanieś parametry na film"), isOn: $addsOverlay)
                .font(.headline)
                .tint(.tougeCyan)

            if addsOverlay {
                Picker(localized("Szablon HUD"), selection: templateSelection) {
                    ForEach(overlayStore.templates) { template in
                        Text(template.name).tag(template.id)
                    }
                }
                .pickerStyle(.menu)

                Button {
                    showingOverlayManager = true
                } label: {
                    Label(localized("Edytuj szablony nakładek"), systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
            }

            VStack(alignment: .leading, spacing: 5) {
                Picker(localized("Jakość eksportu"), selection: $exportQuality) {
                    ForEach(DriveVideoExportQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
                .pickerStyle(.menu)

                Text(exportQuality.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
    }

    private func selectedWidgetControls(_ widget: VideoOverlayElement) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(widgetTitle(widget)).font(.subheadline.weight(.semibold))
                Text(localized("Rozmiar widgetu"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                resizeWidget(widget.id, by: -0.1)
            } label: {
                Image(systemName: "minus").frame(width: 44, height: 44)
            }
            .accessibilityLabel(localized("Zmniejsz widget"))
            Text(widget.sizeMultiplier.formatted(.percent.precision(.fractionLength(0))))
                .font(.caption.monospacedDigit())
                .accessibilityIdentifier("video-widget-scale")
            Button {
                resizeWidget(widget.id, by: 0.1)
            } label: {
                Image(systemName: "plus").frame(width: 44, height: 44)
            }
            .accessibilityLabel(localized("Powiększ widget"))
            .accessibilityIdentifier("video-enlarge-widget")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
    }

    private func resizeWidget(_ id: UUID, by delta: Double) {
        guard let index = overlayDraft.elements.firstIndex(where: { $0.id == id }) else { return }
        overlayDraft.elements[index].setSizeMultiplier(overlayDraft.elements[index].sizeMultiplier + delta)
    }

    @discardableResult
    private func saveProject() -> Bool {
        alignment.persist(to: recording)
        recording.preferredOverlayTemplateID = overlayDraft.id
        recording.editorDraft = DriveVideoEditorDraft(
            overlay: overlayDraft, showsOverlay: addsOverlay, rangeStart: exportRangeStart, rangeEnd: exportRangeEnd
        )
        do {
            try modelContext.save()
            return true
        } catch {
            projectSaveError = error.localizedDescription
            return false
        }
    }

    private var exportButton: some View {
        Button {
            Task {
                guard saveProject() else { return }
                let trimmedAlignment = exportAlignment
                await exporter.export(
                    recording: recording,
                    samples: exportSamples(),
                    template: addsOverlay ? overlayDraft : nil,
                    alignment: trimmedAlignment,
                    telemetryStartDate: trimmedAlignment.telemetryStartDate(session: session),
                    quality: exportQuality
                )
            }
        } label: {
            Label(localized("Zapisz film w Zdjęciach"), systemImage: "square.and.arrow.down.fill")
                .font(.headline.weight(.black))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
        }
        .buttonStyle(.borderedProminent)
        .tint(.tougeCyan)
        .disabled(exporter.state.isWorking || player == nil || selectedExportDuration <= 0)
        .accessibilityIdentifier("video-export")
    }

    private var exportRangeSelector: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(localized("WYBIERZ FRAGMENT DO EKSPORTU"))
                        .font(.caption2.weight(.black))
                        .tracking(0.9)
                        .foregroundStyle(Color.tougeYellow)
                    Text(selectedExportDuration.videoPreciseDurationText)
                        .font(.title3.monospacedDigit().weight(.black))
                }
                Spacer()
                Text("\(exportRangeStart.videoPreciseDurationText) – \(exportRangeEnd.videoPreciseDurationText)")
                    .accessibilityIdentifier("video-trim-range")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 0) {
                Button {
                    togglePreviewPlayback()
                } label: {
                    Image(systemName: isPreviewPlaying ? "pause.fill" : "play.fill")
                        .font(.title2.weight(.black))
                        .frame(width: 54, height: 76)
                        .background(Color.white.opacity(0.13))
                }
                .buttonStyle(.plain)
                .clipShape(RoundedRectangle(cornerRadius: 11))
                .accessibilityLabel(isPreviewPlaying ? localized("Pauza") : localized("Odtwórz wybrany fragment"))
                .disabled(player == nil || alignment.duration <= 0)

                VideoExportRangeSelector(
                    start: $exportRangeStart,
                    end: $exportRangeEnd,
                    position: $previewRelativeSeconds,
                    scrubPosition: $exportScrubPosition,
                    totalDuration: alignment.duration,
                    thumbnails: exportRangeThumbnails,
                    onScrub: { scrubExportPreview(to: $0, exactly: false) },
                    onScrubEnded: { scrubExportPreview(to: $0, exactly: true) }
                )
                .frame(height: 76)
            }
            HStack(spacing: 8) {
                Button(localized("Początek tutaj")) {
                    exportRangeStart = min(previewRelativeSeconds, exportRangeEnd - minimumExportDuration)
                    keepPreviewInsideExportRange()
                }
                .accessibilityIdentifier("video-mark-start")
                .disabled(previewRelativeSeconds <= exportRangeStart || selectedExportDuration <= minimumExportDuration)
                Button(localized("Koniec tutaj")) {
                    exportRangeEnd = max(previewRelativeSeconds, exportRangeStart + minimumExportDuration)
                    keepPreviewInsideExportRange()
                }
                .accessibilityIdentifier("video-mark-end")
                .disabled(previewRelativeSeconds >= exportRangeEnd || selectedExportDuration <= minimumExportDuration)
                Spacer(minLength: 0)
                Button {
                    exportRangeStart = 0
                    exportRangeEnd = alignment.duration
                    resetPreview()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .frame(minWidth: 42, minHeight: 44)
                }
                .accessibilityLabel(localized("Resetuj przycięcie"))
                .accessibilityIdentifier("video-reset-trim")
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderless)
            Text(localized("Przeciągnij uchwyty lub wskaż klatkę i ustaw początek albo koniec."))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
        .allowsHitTesting(!exporter.state.isWorking)
        .opacity(exporter.state.isWorking ? 0.62 : 1)
    }

    private var minimumExportDuration: Double {
        min(1, max(0.1, alignment.duration))
    }

    private var selectedExportDuration: Double {
        max(0, exportRangeEnd - exportRangeStart)
    }

    private var exportAlignment: DriveVideoTimelineAlignment {
        alignment.trimming(
            relativeStart: exportRangeStart,
            duration: selectedExportDuration,
            videoDuration: recording.duration,
            telemetryDuration: telemetryDuration
        )
    }

    private func exportSamples() -> [TelemetryHistorySample] {
        let sessionID = recording.sessionID
        let startedAt = session.startedAt.addingTimeInterval(-0.25)
        let endedAt = session.endedAt.addingTimeInterval(0.25)
        let descriptor = FetchDescriptor<TelemetryHistorySample>(
            predicate: #Predicate { sample in
                sample.session?.id == sessionID && sample.timestamp >= startedAt && sample.timestamp <= endedAt
            },
            sortBy: [SortDescriptor(\.timestamp)]
        )
        return (try? modelContext.fetch(descriptor)) ?? samples
    }

    private var previewSample: TelemetryHistorySample? {
        guard let previewTelemetryTime else { return sample ?? samples.first }
        return samples.videoNearest(to: previewTelemetryTime)
    }

    private var templateSelection: Binding<UUID> {
        Binding(
            get: { overlayDraft.id },
            set: { id in
                overlayDraft = overlayStore.template(id: id)
                selectedElementID = nil
            }
        )
    }

    private var synchronizationEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Label(localized("DOPASUJ PARAMETRY DO FILMU"), systemImage: "timeline.selection")
                    .font(.system(size: 11, weight: .black))
                    .tracking(1)
                    .foregroundStyle(Color.tougeCyan)
                Text(String(
                    format: localized("Film ma %@. Wybierz moment przejazdu, od którego ma rozpocząć się ten fragment parametrów."),
                    alignment.duration.videoPreciseDurationText
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            TelemetryFragmentSelector(
                start: telemetryStartBinding,
                duration: alignment.duration,
                totalDuration: telemetryDuration,
                values: timelineSpeedValues
            )

            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.tougeMint)
                Text(String(
                    format: localized("Do eksportu: dane %@–%@ z przejazdu %@"),
                    alignment.telemetryStartSeconds.videoPreciseDurationText,
                    alignment.telemetryEndSeconds.videoPreciseDurationText,
                    telemetryDuration.videoPreciseDurationText
                ))
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)

            DisclosureGroup(isExpanded: $showsAdvancedAlignment) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(localized("Tutaj możesz dodatkowo przyciąć początek lub koniec filmu oraz niezależnie przesunąć obie osie czasu."))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    TimelineAlignmentTrack(
                        title: localized("FILM Z GALERII"),
                        icon: "film.stack",
                        totalDuration: recording.duration,
                        start: videoStartBinding,
                        duration: durationBinding
                    ) {
                        VideoTimelineBackdrop(thumbnails: thumbnails)
                    }

                    TimelineAlignmentTrack(
                        title: localized("DANE PRZEJAZDU"),
                        icon: "waveform.path.ecg",
                        totalDuration: telemetryDuration,
                        start: telemetryStartBinding,
                        duration: durationBinding
                    ) {
                        TelemetryTimelineBackdrop(values: timelineSpeedValues)
                    }

                    HStack(spacing: 8) {
                        TimelineNudgeControl(
                            title: localized("Początek filmu"),
                            value: videoStartBinding,
                            maximum: max(0, recording.duration - alignment.duration)
                        )
                        TimelineNudgeControl(
                            title: localized("Początek danych"),
                            value: telemetryStartBinding,
                            maximum: max(0, telemetryDuration - alignment.duration)
                        )
                    }
                }
                .padding(.top, 12)
            } label: {
                Label(localized("Zaawansowane przycinanie obu osi"), systemImage: "slider.horizontal.3")
                    .font(.caption.weight(.black))
            }
            .tint(.tougeCyan)
        }
        .padding(16)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
    }

    private var telemetryDuration: Double {
        max(session.duration, samples.last?.timestamp.timeIntervalSince(session.startedAt) ?? 0, 0.1)
    }

    private var videoStartBinding: Binding<Double> {
        Binding(
            get: { alignment.videoStartSeconds },
            set: { newValue in
                alignment.videoStartSeconds = min(max(0, newValue), max(0, recording.duration - alignment.duration))
                resetPreview()
            }
        )
    }

    private var telemetryStartBinding: Binding<Double> {
        Binding(
            get: { alignment.telemetryStartSeconds },
            set: { newValue in
                alignment.telemetryStartSeconds = min(max(0, newValue), max(0, telemetryDuration - alignment.duration))
                previewTelemetryTime = session.startedAt.addingTimeInterval(
                    alignment.telemetryStartSeconds + previewRelativeSeconds
                )
            }
        )
    }

    private var durationBinding: Binding<Double> {
        Binding(
            get: { alignment.duration },
            set: { newValue in
                let maximum = min(
                    recording.duration - alignment.videoStartSeconds,
                    telemetryDuration - alignment.telemetryStartSeconds
                )
                alignment.duration = min(max(0.1, newValue), max(0.1, maximum))
                resetPreview()
            }
        )
    }

    @MainActor
    private func preparePreview() async {
        player?.pause()
        player = nil
        fileIsMissing = false
        guard let url = try? DriveVideoFileStore.url(for: recording),
              FileManager.default.fileExists(atPath: url.path) else {
            fileIsMissing = true
            return
        }
        let newPlayer = AVPlayer(url: url)
        player = newPlayer
        await newPlayer.seek(
            to: CMTime(seconds: alignment.videoStartSeconds + exportRangeStart, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        previewTelemetryTime = session.startedAt.addingTimeInterval(
            alignment.telemetryStartSeconds + exportRangeStart
        )
        previewRelativeSeconds = exportRangeStart
        isPreviewPlaying = false
        while !Task.isCancelled, player === newPlayer {
            let seconds = newPlayer.currentTime().seconds
            let playing = newPlayer.timeControlStatus == .playing
            if isPreviewPlaying != playing {
                isPreviewPlaying = playing
            }
            if playing, seconds.isFinite {
                let relative = min(max(0, seconds - alignment.videoStartSeconds), alignment.duration)
                if abs(previewRelativeSeconds - relative) >= 1.0 / 30.0 {
                    previewRelativeSeconds = relative
                    previewTelemetryTime = session.startedAt.addingTimeInterval(alignment.telemetryStartSeconds + relative)
                }
                if relative > exportRangeEnd + 0.05 {
                    newPlayer.pause()
                    let restart = exportRangeStart
                    await newPlayer.seek(
                        to: CMTime(seconds: alignment.videoStartSeconds + restart, preferredTimescale: 600),
                        toleranceBefore: .zero,
                        toleranceAfter: .zero
                    )
                    previewRelativeSeconds = restart
                    previewTelemetryTime = session.startedAt.addingTimeInterval(
                        alignment.telemetryStartSeconds + restart
                    )
                    isPreviewPlaying = false
                }
            }
            try? await Task.sleep(for: .milliseconds(playing ? 33 : 300))
        }
    }

    @MainActor
    private func loadTimelineThumbnails() async {
        guard let url = try? DriveVideoFileStore.url(for: recording),
              FileManager.default.fileExists(atPath: url.path) else { return }
        let loaded = await VideoTimelineThumbnailLoader.load(
            url: url,
            duration: recording.duration,
            count: recording.pixelHeight > recording.pixelWidth ? 5 : 7
        )
        guard !Task.isCancelled, showsAdvancedAlignment else { return }
        thumbnails = loaded
    }

    @MainActor
    private func loadExportRangeThumbnails() async {
        guard let url = try? DriveVideoFileStore.url(for: recording),
              FileManager.default.fileExists(atPath: url.path) else { return }
        let loaded = await VideoTimelineThumbnailLoader.load(
            url: url,
            start: alignment.videoStartSeconds,
            duration: alignment.duration,
            count: recording.pixelHeight > recording.pixelWidth ? 8 : 10
        )
        guard !Task.isCancelled else { return }
        exportRangeThumbnails = loaded
    }

    private func scrubExportPreview(to relativeSeconds: Double, exactly: Bool) {
        playsSelectedExportRange = false
        updatePreviewPosition(relativeSeconds, exactly: exactly)
    }

    private func seekPreview(to seconds: Double, exactly: Bool = true) {
        player?.currentItem?.cancelPendingSeeks()
        let tolerance = exactly ? CMTime.zero : CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        player?.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: tolerance,
            toleranceAfter: tolerance
        )
    }

    private func updatePreviewPosition(_ relative: Double, exactly: Bool) {
        player?.pause()
        isPreviewPlaying = false
        let clamped = VideoExportRangeMath.clampCursor(
            relative,
            start: exportRangeStart,
            end: exportRangeEnd
        )
        previewRelativeSeconds = clamped
        previewTelemetryTime = session.startedAt.addingTimeInterval(
            alignment.telemetryStartSeconds + clamped
        )
        seekPreview(to: alignment.videoStartSeconds + clamped, exactly: exactly)
    }

    private func keepPreviewInsideExportRange() {
        let clamped = VideoExportRangeMath.clampCursor(
            previewRelativeSeconds,
            start: exportRangeStart,
            end: exportRangeEnd
        )
        guard abs(clamped - previewRelativeSeconds) > 0.000_1 else { return }
        updatePreviewPosition(clamped, exactly: true)
    }

    private func togglePreviewPlayback() {
        guard let player else { return }
        if player.timeControlStatus == .playing {
            player.pause()
            isPreviewPlaying = false
            return
        }
        if previewRelativeSeconds < exportRangeStart - 0.05 || previewRelativeSeconds >= exportRangeEnd - 0.05 {
            resetPreview()
        }
        playsSelectedExportRange = true
        player.play()
        isPreviewPlaying = true
    }

    private func resetPreview() {
        player?.pause()
        isPreviewPlaying = false
        playsSelectedExportRange = true
        previewRelativeSeconds = exportRangeStart
        previewTelemetryTime = session.startedAt.addingTimeInterval(
            alignment.telemetryStartSeconds + exportRangeStart
        )
        seekPreview(to: alignment.videoStartSeconds + exportRangeStart)
    }

    @ViewBuilder
    private var exportStatus: some View {
        switch exporter.state {
        case .idle:
            EmptyView()
        case let .rendering(progress):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(localized("Renderowanie filmu…"))
                    Spacer()
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                }
                .font(.caption.weight(.bold))
                ProgressView(value: progress).tint(.tougeCyan)
                Button(localized("Anuluj eksport"), role: .cancel) { exporter.cancel() }
                    .font(.caption.weight(.bold))
            }
        case .savingToPhotos:
            Label(localized("Zapisywanie w aplikacji Zdjęcia…"), systemImage: "photo.badge.arrow.down")
                .font(.caption.weight(.bold))
        case .completed:
            Label(localized("Film został zapisany w aplikacji Zdjęcia."), systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.tougeMint)
        case let .failed(message):
            VStack(alignment: .leading, spacing: 5) {
                Label(localized("Nie udało się wyeksportować filmu"), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.tougeOrange)
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct TelemetryFragmentSelector: View {
    @Binding var start: Double
    let duration: Double
    let totalDuration: Double
    let values: [Double]

    private var maximumStart: Double { max(0, totalDuration - duration) }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(localized("POCZĄTEK DANYCH Z PRZEJAZDU"))
                        .font(.caption2.weight(.black))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    Text(start.videoPreciseDurationText)
                        .font(.title2.monospacedDigit().weight(.black))
                        .foregroundStyle(Color.tougeCyan)
                }
                Spacer()
                Text("\(start.videoPreciseDurationText) – \((start + duration).videoPreciseDurationText)")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(Color.tougeMint)
            }

            TelemetryFragmentOverview(
                values: values,
                start: start,
                duration: duration,
                totalDuration: totalDuration
            )
            .frame(height: 58)

            Slider(
                value: $start,
                in: 0...max(0.001, maximumStart)
            )
            .tint(.tougeCyan)
            .disabled(maximumStart <= 0)

            HStack(spacing: 7) {
                nudgeButton(seconds: -10)
                nudgeButton(seconds: -1)
                Spacer(minLength: 4)
                nudgeButton(seconds: 1)
                nudgeButton(seconds: 10)
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
    }

    private func nudgeButton(seconds: Double) -> some View {
        Button {
            start = min(maximumStart, max(0, start + seconds))
        } label: {
            Text(seconds > 0 ? "+\(Int(seconds)) s" : "\(Int(seconds)) s")
                .font(.caption.monospacedDigit().weight(.black))
                .frame(minWidth: 48)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(
            maximumStart <= 0 ||
            (seconds < 0 && start <= 0) ||
            (seconds > 0 && start >= maximumStart)
        )
    }
}

private struct TelemetryFragmentOverview: View {
    let values: [Double]
    let start: Double
    let duration: Double
    let totalDuration: Double

    var body: some View {
        GeometryReader { proxy in
            let safeTotal = max(0.1, totalDuration)
            let x = proxy.size.width * start / safeTotal
            let width = max(6, proxy.size.width * duration / safeTotal)
            ZStack(alignment: .leading) {
                TelemetryTimelineBackdrop(values: values)
                Color.black.opacity(0.32)
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.tougeCyan.opacity(0.2))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Color.tougeCyan, lineWidth: 2)
                    }
                    .frame(width: min(width, proxy.size.width - x))
                    .offset(x: x)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

private struct TimelineAlignmentTrack<Backdrop: View>: View {
    let title: String
    let icon: String
    let totalDuration: Double
    @Binding var start: Double
    @Binding var duration: Double
    @ViewBuilder let backdrop: () -> Backdrop

    @State private var dragStart: Double?
    @State private var dragDuration: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.caption2.weight(.black))
                    .tracking(0.8)
                Spacer()
                Text("\(start.videoPreciseDurationText) — \((start + duration).videoPreciseDurationText)")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.secondary)
            }

            GeometryReader { proxy in
                let safeTotal = max(0.1, totalDuration)
                let selectionX = proxy.size.width * start / safeTotal
                let selectionWidth = max(18, proxy.size.width * duration / safeTotal)
                ZStack(alignment: .leading) {
                    backdrop()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    Color.black.opacity(0.62)
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.tougeCyan.opacity(0.12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.tougeCyan, lineWidth: 2)
                        }
                        .frame(width: min(selectionWidth, proxy.size.width - selectionX))
                        .offset(x: selectionX)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    let origin = dragStart ?? start
                                    dragStart = origin
                                    let delta = value.translation.width / max(1, proxy.size.width) * safeTotal
                                    start = min(max(0, origin + delta), max(0, safeTotal - duration))
                                }
                                .onEnded { _ in dragStart = nil }
                        )
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 5, height: 38)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                        .offset(x: min(proxy.size.width - 5, selectionX + selectionWidth - 2.5))
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    let origin = dragDuration ?? duration
                                    dragDuration = origin
                                    let delta = value.translation.width / max(1, proxy.size.width) * safeTotal
                                    duration = min(max(0.1, origin + delta), max(0.1, safeTotal - start))
                                }
                                .onEnded { _ in dragDuration = nil }
                        )
                }
            }
            .frame(height: 62)
        }
    }
}

private struct VideoEditorPlayerSurface: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: Surface, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

private struct VideoTimelineBackdrop: View {
    let thumbnails: [CGImage]

    var body: some View {
        GeometryReader { geometry in
            let count = max(1, thumbnails.count)
            let width = geometry.size.width / CGFloat(count)
            HStack(spacing: 0) {
                if thumbnails.isEmpty {
                    Color.white.opacity(0.08)
                } else {
                    ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, thumbnail in
                        Image(decorative: thumbnail, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: width, height: geometry.size.height)
                            .clipped()
                    }
                }
            }
        }
        .clipped()
    }
}

private struct VideoExportScrubPosition: Hashable {
    enum Edge: Hashable {
        case start
        case end
        case cursor
    }

    let edge: Edge
    let relativeSeconds: Double
}

private struct VideoExportRangeSelector: View {
    @Binding var start: Double
    @Binding var end: Double
    @Binding var position: Double
    @Binding var scrubPosition: VideoExportScrubPosition?
    let totalDuration: Double
    let thumbnails: [CGImage]
    let onScrub: (Double) -> Void
    let onScrubEnded: (Double) -> Void

    @State private var initialStart: Double?
    @State private var initialEnd: Double?

    private let handleWidth: CGFloat = 28

    var body: some View {
        GeometryReader { proxy in
            let safeTotal = max(0.1, totalDuration)
            let width = max(1, proxy.size.width)
            let leftX = width * start / safeTotal
            let rightX = width * end / safeTotal
            let cursorSeconds = VideoExportRangeMath.clampCursor(position, start: start, end: end)
            let cursorX = width * cursorSeconds / safeTotal
            let minimumDuration = min(1, safeTotal)

            ZStack(alignment: .leading) {
                VideoTimelineBackdrop(thumbnails: thumbnails)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                Color.clear
                    .frame(width: width, height: proxy.size.height)
                    .contentShape(Rectangle())
                    .gesture(cursorGesture(width: width, totalDuration: safeTotal))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(localized("Podgląd fragmentu"))
                    .accessibilityValue(cursorSeconds.videoPreciseDurationText)
                    .accessibilityIdentifier("video-trim-track")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: onScrubEnded(min(end, cursorSeconds + 0.1))
                        case .decrement: onScrubEnded(max(start, cursorSeconds - 0.1))
                        @unknown default: break
                        }
                    }

                Color.black.opacity(0.65)
                    .frame(width: max(0, leftX))
                    .allowsHitTesting(false)

                Color.black.opacity(0.65)
                    .frame(width: max(0, width - rightX))
                    .offset(x: rightX)
                    .allowsHitTesting(false)

                Rectangle()
                    .fill(Color.clear)
                    .frame(width: max(0, rightX - leftX))
                    .overlay {
                        Rectangle().stroke(Color.tougeYellow, lineWidth: 3)
                    }
                    .offset(x: leftX)
                    .allowsHitTesting(false)

                Capsule()
                    .fill(Color.white)
                    .frame(width: 4, height: 66)
                    .shadow(color: .black.opacity(0.85), radius: 2)
                    .overlay(alignment: .top) {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 10, height: 10)
                            .offset(y: -3)
                    }
                    .offset(x: min(max(0, cursorX - 2), max(0, width - 4)), y: 5)
                    .allowsHitTesting(false)
                    .zIndex(1)

                rangeHandle(systemImage: "chevron.compact.left")
                    .offset(x: min(max(0, leftX), max(0, width - handleWidth)))
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let origin = initialStart ?? start
                                initialStart = origin
                                let delta = value.translation.width / width * safeTotal
                                start = min(max(0, origin + delta), max(0, end - minimumDuration))
                                position = start
                                scrubPosition = VideoExportScrubPosition(edge: .start, relativeSeconds: start)
                                onScrub(start)
                            }
                            .onEnded { _ in
                                initialStart = nil
                                onScrubEnded(start)
                                scrubPosition = nil
                            }
                    )
                    .accessibilityLabel(localized("Początek eksportu"))
                    .accessibilityValue(start.videoPreciseDurationText)
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: start = min(start + 0.1, max(0, end - minimumDuration))
                        case .decrement: start = max(start - 0.1, 0)
                        @unknown default: return
                        }
                        onScrubEnded(start)
                    }

                rangeHandle(systemImage: "chevron.compact.right")
                    .offset(x: min(max(0, rightX - handleWidth), max(0, width - handleWidth)))
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let origin = initialEnd ?? end
                                initialEnd = origin
                                let delta = value.translation.width / width * safeTotal
                                end = max(min(safeTotal, origin + delta), min(safeTotal, start + minimumDuration))
                                position = end
                                scrubPosition = VideoExportScrubPosition(edge: .end, relativeSeconds: end)
                                onScrub(end)
                            }
                            .onEnded { _ in
                                initialEnd = nil
                                onScrubEnded(end)
                                scrubPosition = nil
                            }
                    )
                    .accessibilityLabel(localized("Koniec eksportu"))
                    .accessibilityValue(end.videoPreciseDurationText)
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: end = min(end + 0.1, safeTotal)
                        case .decrement: end = max(end - 0.1, min(safeTotal, start + minimumDuration))
                        @unknown default: return
                        }
                        onScrubEnded(end)
                    }
            }
            .background(Color.white.opacity(0.08))
            .clipped()
            .overlay(alignment: .topLeading) {
                if let scrubPosition {
                    let anchorX = switch scrubPosition.edge {
                    case .start: leftX + handleWidth / 2
                    case .end: rightX - handleWidth / 2
                    case .cursor: cursorX
                    }
                    Text(scrubPosition.relativeSeconds.videoPreciseDurationText)
                        .font(.caption.monospacedDigit().weight(.black))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.tougeYellow, in: Capsule())
                        .shadow(color: .black.opacity(0.5), radius: 4, y: 2)
                        .offset(x: min(max(0, anchorX - 31), max(0, width - 62)), y: -34)
                }
            }
        }
    }

    private func rangeHandle(systemImage: String) -> some View {
        ZStack {
            Rectangle().fill(Color.tougeYellow)
            Image(systemName: systemImage)
                .font(.title2.weight(.black))
                .foregroundStyle(.black)
        }
        .frame(width: handleWidth)
        .contentShape(Rectangle().inset(by: -8))
        .zIndex(2)
    }

    private func cursorGesture(width: CGFloat, totalDuration: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let seconds = Double(value.location.x / max(1, width)) * totalDuration
                let clamped = VideoExportRangeMath.clampCursor(seconds, start: start, end: end)
                position = clamped
                scrubPosition = VideoExportScrubPosition(edge: .cursor, relativeSeconds: clamped)
                onScrub(clamped)
            }
            .onEnded { value in
                let seconds = Double(value.location.x / max(1, width)) * totalDuration
                let clamped = VideoExportRangeMath.clampCursor(seconds, start: start, end: end)
                position = clamped
                onScrubEnded(clamped)
                scrubPosition = nil
            }
    }
}

enum VideoExportRangeMath {
    static func clampCursor(_ position: Double, start: Double, end: Double) -> Double {
        min(max(position, min(start, end)), max(start, end))
    }
}

private struct TelemetryTimelineBackdrop: View {
    let values: [Double]

    var body: some View {
        Canvas { context, size in
            guard values.count > 1 else { return }
            let maximum = max(1, values.max() ?? 1)
            var path = Path()
            for index in values.indices {
                let x = size.width * CGFloat(index) / CGFloat(max(1, values.count - 1))
                let y = size.height * (1 - CGFloat(values[index] / maximum))
                if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(.tougeMint), lineWidth: 2)
        }
        .background(Color.tougeMint.opacity(0.08))
    }
}

private struct TimelineNudgeControl: View {
    let title: String
    @Binding var value: Double
    let maximum: Double

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.caption2.weight(.black)).foregroundStyle(.secondary)
            HStack(spacing: 5) {
                Button { value = max(0, value - 1) } label: { Image(systemName: "minus") }
                Text(value.videoPreciseDurationText)
                    .font(.caption.monospacedDigit().weight(.black))
                    .frame(minWidth: 54)
                Button { value = min(maximum, value + 1) } label: { Image(systemName: "plus") }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(9)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }
}

private enum VideoTimelineThumbnailLoader {
    nonisolated static func frame(url: URL, at seconds: Double) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        return try? await generator.image(at: time).image
    }

    nonisolated static func load(
        url: URL,
        start: Double = 0,
        duration: Double,
        count: Int
    ) async -> [CGImage] {
        guard duration > 0, count > 0 else { return [] }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 280, height: 140)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.35, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.35, preferredTimescale: 600)
        var images: [CGImage] = []
        for index in 0..<count {
            guard !Task.isCancelled else { break }
            let fraction = (Double(index) + 0.5) / Double(count)
            let time = CMTime(seconds: start + duration * fraction, preferredTimescale: 600)
            if let result = try? await generator.image(at: time) {
                images.append(result.image)
            }
        }
        return images
    }
}

private extension Array where Element == TelemetryHistorySample {
    func videoTimelineValues(maxPoints: Int) -> [Double] {
        guard count > maxPoints, maxPoints > 1 else { return map(\.speedKPH) }
        let step = Double(count - 1) / Double(maxPoints - 1)
        return (0..<maxPoints).map { index in
            self[Swift.min(count - 1, Int((Double(index) * step).rounded()))].speedKPH
        }
    }

    func videoNearest(to timestamp: Date) -> TelemetryHistorySample? {
        guard !isEmpty else { return nil }
        var lower = 0
        var upper = count
        while lower < upper {
            let middle = (lower + upper) / 2
            if self[middle].timestamp < timestamp { lower = middle + 1 } else { upper = middle }
        }
        if lower == 0 { return self[0] }
        if lower == count { return self[count - 1] }
        let before = self[lower - 1]
        let after = self[lower]
        return abs(before.timestamp.timeIntervalSince(timestamp)) <= abs(after.timestamp.timeIntervalSince(timestamp))
            ? before : after
    }
}

private extension TimeInterval {
    var videoDurationText: String {
        let total = max(0, Int(self.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    var videoPreciseDurationText: String {
        let safe = max(0, self)
        let minutes = Int(safe) / 60
        let seconds = safe - Double(minutes * 60)
        return String(format: "%d:%04.1f", minutes, seconds)
    }
}
