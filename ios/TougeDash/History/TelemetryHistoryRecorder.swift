import CoreLocation
import Foundation
import SwiftData

@MainActor
final class TelemetryHistoryRecorder: ObservableObject {
    static let sampleInterval: TimeInterval = 0.1
    static let newSessionGap: TimeInterval = 90
    private static let manuallyClosedSessionKeyPrefix = "TougeDash.history.manuallyClosedSession"

    let locationTracker: LocationTrackingService
    let segmentSettings: DriveSegmentSettingsStore

    private let container: ModelContainer
    private var retentionTask: Task<Void, Never>?
    private let context: ModelContext
    private let defaults: UserDefaults
    private var vehicleID: UUID
    private var activeSession: DriveSession?
    private var lastRecordedAt = Date.distantPast
    private var lastSavedAt = Date.distantPast
    private var lastDistanceLocation: RecordedLocation?
    private var lastChartSampleAt = Date.distantPast
    private var pendingSamples: [TelemetryHistorySample] = []

    init(
        container: ModelContainer,
        locationTracker: LocationTrackingService,
        segmentSettings: DriveSegmentSettingsStore? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.container = container
        context = ModelContext(container)
        context.autosaveEnabled = false
        self.defaults = defaults
        self.segmentSettings = segmentSettings ?? DriveSegmentSettingsStore(defaults: defaults)
        vehicleID = LocalVehicleIdentity.resolve()
        self.locationTracker = locationTracker
        restoreRecentSession()
        scheduleRetention()

    }

    struct RecordingChange: Equatable, Sendable {
        let sessionBecamePending: Bool
        let sessionID: UUID
        let previousSessionID: UUID?
        let boundaryAt: Date?
    }

    @discardableResult
    func record(_ snapshot: TelemetrySnapshot, at timestamp: Date = .now) -> RecordingChange? {
        guard timestamp.timeIntervalSince(lastRecordedAt) >= Self.sampleInterval else { return nil }

        let previousSessionID = activeSession?.id
        let session = resolveSession(at: timestamp)
        let isNewSession = previousSessionID != session.id
        let wasPending = !isNewSession && session.syncState != .synced
        let location = freshLocation(at: timestamp)
        let chartEligible = timestamp.timeIntervalSince(lastChartSampleAt) >= 0.5
        let sample = TelemetryHistorySample(
            snapshot: snapshot,
            timestamp: timestamp,
            location: location,
            chartEligible: chartEligible
        )
        context.insert(sample)
        pendingSamples.append(sample)

        update(session, with: sample, location: location)
        lastRecordedAt = timestamp
        if chartEligible { lastChartSampleAt = timestamp }

        if timestamp.timeIntervalSince(lastSavedAt) >= 5 {
            saveNow()
            lastSavedAt = timestamp
        }
        return RecordingChange(
            sessionBecamePending: isNewSession || !wasPending,
            sessionID: session.id,
            previousSessionID: isNewSession ? previousSessionID : nil,
            boundaryAt: isNewSession && previousSessionID != nil ? timestamp : nil
        )
    }

    @Published private(set) var activeSessionID: UUID?
    var activeSessionSampleCount: Int { activeSession?.sampleCount ?? 0 }

    @discardableResult
    func finishActiveSessionForManualSplit(at timestamp: Date = .now) -> UUID? {
        guard let session = activeSession else { return nil }
        defaults.set(session.id.uuidString, forKey: manuallyClosedSessionKey)
        session.modifiedAt = timestamp
        session.syncState = session.remoteID == nil ? .local : .changedAfterSync
        session.revision += 1
        saveNow()
        activeSession = nil
        activeSessionID = nil
        lastDistanceLocation = nil
        lastRecordedAt = .distantPast
        lastChartSampleAt = .distantPast
        return session.id
    }

    func activateVehicle(_ id: UUID) {
        guard vehicleID != id else { return }
        saveNow()
        vehicleID = id
        activeSession = nil
        activeSessionID = nil
        lastDistanceLocation = nil
        lastRecordedAt = .distantPast
        lastChartSampleAt = .distantPast
        restoreRecentSession()
    }

    func saveNow() {
        PerformanceDiagnostics.measure("history.save") { savePendingSamples() }
    }

    private func savePendingSamples() {
        // Updating the inverse relationship per sample repeatedly walks the entire
        // drive. Attach one batch per save, preserving the existing cascade schema.
        if let activeSession, !pendingSamples.isEmpty {
            activeSession.samples.append(contentsOf: pendingSamples)
            pendingSamples.removeAll(keepingCapacity: true)
        }
        try? context.save()
        lastSavedAt = .now
    }

    func recordAcceleration(_ attempt: AccelerationAttempt) {
        context.insert(attempt)
        if let session = activeSession, session.id == attempt.sessionID {
            session.modifiedAt = .now
            session.syncState = session.remoteID == nil ? .local : .changedAfterSync
            session.revision += 1
        }
        saveNow()
    }

    #if DEBUG
    // Explicit opt-in fixture for comparing the real editors on both platforms.
    func seedPreviewVideoIfNeeded() async {
        guard let path = ProcessInfo.processInfo.environment["TOUGE_DASH_VIDEO_PREVIEW_PATH"],
              let session = try? context.fetch(FetchDescriptor<DriveSession>()).first,
              (try? context.fetchCount(FetchDescriptor<DriveVideoRecording>())) == 0 else { return }
        do {
            let source = URL(fileURLWithPath: path)
            let metadata = try await DriveVideoAssetInspector.metadata(for: source)
            let destination = try DriveVideoFileStore.directoryURL().appending(path: "parity-drive.mp4")
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: source, to: destination)
            let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
            context.insert(DriveVideoRecording(
                sessionID: session.id, fileName: destination.lastPathComponent,
                startedAt: session.startedAt, endedAt: session.startedAt.addingTimeInterval(metadata.duration),
                duration: metadata.duration, fileSizeBytes: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                pixelWidth: metadata.width, pixelHeight: metadata.height, framesPerSecond: metadata.framesPerSecond,
                cameraName: "Parity fixture", hasAudio: metadata.hasAudio, sourceKind: .photoLibrary,
                sourceDisplayName: "parity-drive.mp4", videoTrimStartSeconds: 0,
                telemetryTrimStartSeconds: 0, exportDurationSeconds: min(metadata.duration, session.duration)
            ))
            try context.save()
        } catch { assertionFailure("Unable to prepare video comparison fixture: \(error)") }
    }

    func seedPreviewDataIfNeeded() {
        var descriptor = FetchDescriptor<DriveSession>()
        descriptor.fetchLimit = 1
        guard (try? context.fetchCount(descriptor)) == 0 else { return }

        let start = Calendar.current.date(byAdding: .hour, value: -19, to: .now) ?? .now.addingTimeInterval(-68_400)
        let session = DriveSession(vehicleID: vehicleID, startedAt: start)
        context.insert(session)

        var previousLocation: RecordedLocation?
        for index in 0..<300 {
            let elapsed = Double(index) * 4
            let phase = Double(index) / 18
            var snapshot = TelemetrySnapshot.preview
            snapshot.rpm = 2_200 + sin(phase) * 1_100 + max(0, sin(phase * 0.37)) * 2_700
            snapshot.speedKPH = max(0, 62 + sin(phase * 0.52) * 38)
            snapshot.boostBar = max(-0.25, -0.05 + sin(phase * 0.83) * 0.55 + max(0, sin(phase * 0.31)) * 0.65)
            snapshot.throttlePercent = max(5, min(100, 42 + sin(phase * 0.7) * 34))
            snapshot.coolantCelsius = 82 + min(14, elapsed / 100) + sin(phase * 0.18) * 1.2
            snapshot.oilTemperatureCelsius = 76 + min(31, elapsed / 70) + sin(phase * 0.22) * 1.8
            snapshot.oilPressureBar = max(1.2, 1.4 + snapshot.rpm / 2_100)
            snapshot.afr = 14.5 - max(0, snapshot.boostBar) * 1.8 + sin(phase) * 0.2
            snapshot.injectorDutyPercent = min(92, 18 + snapshot.rpm / 105 + max(0, snapshot.boostBar) * 20)
            snapshot.updatedAt = start.addingTimeInterval(elapsed)

            let location = RecordedLocation(
                latitude: 52.4032 + Double(index) * 0.000045 + sin(phase * 0.15) * 0.0012,
                longitude: 16.9145 + Double(index) * 0.000075 + cos(phase * 0.17) * 0.0014,
                horizontalAccuracy: 6,
                altitude: 82,
                timestamp: snapshot.updatedAt
            )
            let sample = TelemetryHistorySample(
                snapshot: snapshot,
                timestamp: snapshot.updatedAt,
                location: location,
                session: session
            )
            context.insert(sample)
            update(session, with: sample, location: location, previousLocation: previousLocation)
            previousLocation = location
        }
        try? context.save()
    }
    #endif

    private func resolveSession(at timestamp: Date) -> DriveSession {
        if let activeSession,
           timestamp.timeIntervalSince(activeSession.endedAt) <= Self.newSessionGap,
           timestamp.timeIntervalSince(activeSession.startedAt) < segmentSettings.length.duration {
            return activeSession
        }

        saveNow()
        lastSavedAt = timestamp
        let session = DriveSession(vehicleID: vehicleID, startedAt: timestamp)
        context.insert(session)
        activeSession = session
        activeSessionID = session.id
        try? context.save()
        scheduleRetention()
        defaults.removeObject(forKey: manuallyClosedSessionKey)
        lastDistanceLocation = nil
        return session
    }

    func waitForRetention() async {
        await retentionTask?.value
    }

    private func scheduleRetention() {
        guard retentionTask == nil else { return }
        let container = container
        let activeID = activeSession?.id
        // Construct the ModelActor off the main actor so its context uses a
        // private executor. Never pass live SwiftData models across executors.
        retentionTask = Task { [weak self] in
            await Task.detached(priority: .utility) {
                let worker = HistoryDeletionWorker(modelContainer: container)
                do {
                    try await worker.enforceRetention(keepingActiveSessionID: activeID)
                } catch {
                    PerformanceDiagnostics.shared.event("history.retention failed")
                }
            }.value
            self?.retentionTask = nil
        }
    }

    private func restoreRecentSession() {
        let activeVehicleID = vehicleID
        var descriptor = FetchDescriptor<DriveSession>(
            predicate: #Predicate { $0.vehicleID == activeVehicleID },
            sortBy: [SortDescriptor(\DriveSession.endedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        guard let session = try? context.fetch(descriptor).first,
              defaults.string(forKey: manuallyClosedSessionKey) != session.id.uuidString,
              Date.now.timeIntervalSince(session.endedAt) <= Self.newSessionGap else { return }
        activeSession = session
        activeSessionID = session.id
        lastRecordedAt = session.endedAt

        let sessionID = session.id
        var sampleDescriptor = FetchDescriptor<TelemetryHistorySample>(
            predicate: #Predicate { sample in
                sample.session?.id == sessionID && sample.latitude != nil && sample.longitude != nil
            },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        sampleDescriptor.fetchLimit = 1
        if let lastSample = try? context.fetch(sampleDescriptor).first,
           let latitude = lastSample.latitude,
           let longitude = lastSample.longitude {
            lastDistanceLocation = RecordedLocation(
                latitude: latitude,
                longitude: longitude,
                horizontalAccuracy: lastSample.horizontalAccuracy ?? 0,
                altitude: lastSample.altitude ?? 0,
                timestamp: lastSample.timestamp
            )
        }
    }

    private var manuallyClosedSessionKey: String {
        "\(Self.manuallyClosedSessionKeyPrefix).\(vehicleID.uuidString)"
    }

    private func freshLocation(at timestamp: Date) -> RecordedLocation? {
        guard locationTracker.isEnabled,
              let location = locationTracker.latestLocation,
              abs(timestamp.timeIntervalSince(location.timestamp)) <= 30 else { return nil }
        return location
    }

    private func update(
        _ session: DriveSession,
        with sample: TelemetryHistorySample,
        location: RecordedLocation?,
        previousLocation explicitPreviousLocation: RecordedLocation? = nil
    ) {
        session.endedAt = sample.timestamp
        session.modifiedAt = sample.timestamp
        session.sampleCount += 1
        session.maxRPM = max(session.maxRPM, sample.rpm)
        session.maxSpeedKPH = max(session.maxSpeedKPH, sample.speedKPH)
        session.maxBoostBar = max(session.maxBoostBar, sample.boostBar)
        session.maxCoolantCelsius = max(session.maxCoolantCelsius, sample.coolantCelsius)
        session.maxOilTemperatureCelsius = max(session.maxOilTemperatureCelsius, sample.oilTemperatureCelsius)
        if sample.oilPressureBar > 0 {
            session.minimumOilPressureBar = min(session.minimumOilPressureBar ?? sample.oilPressureBar, sample.oilPressureBar)
        }
        session.syncState = session.remoteID == nil ? .local : .changedAfterSync
        session.revision += 1

        if let location {
            session.containsLocation = true
            let previousLocation = explicitPreviousLocation ?? lastDistanceLocation
            if let previousLocation, previousLocation.timestamp != location.timestamp {
                let previous = CLLocation(latitude: previousLocation.latitude, longitude: previousLocation.longitude)
                let current = CLLocation(latitude: location.latitude, longitude: location.longitude)
                let distance = current.distance(from: previous)
                let interval = location.timestamp.timeIntervalSince(previousLocation.timestamp)
                if distance.isFinite, distance >= 0, interval > 0, distance / interval < 90 {
                    session.distanceMeters += distance
                }
            }
            lastDistanceLocation = location
        }
    }
}
