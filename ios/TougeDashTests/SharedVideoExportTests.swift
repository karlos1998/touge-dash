import AVFoundation
import XCTest
@testable import TougeDash

@MainActor
final class SharedVideoExportTests: XCTestCase {
    func testSharedFixtureExportsTrimmedVideoWithShiftedTelemetry() async throws {
        let bundle = Bundle(for: Self.self)
        let source = try XCTUnwrap(bundle.url(forResource: "parity-drive", withExtension: "mp4"))
        let scenario = try XCTUnwrap(bundle.url(forResource: "parity-export", withExtension: "json"))
        let fixture = try JSONDecoder().decode(ExportFixture.self, from: Data(contentsOf: scenario))
        let origin = Date(timeIntervalSince1970: fixture.originEpochSeconds)
        let samples = (0..<fixture.sampleCount).map { index in
            var snapshot = TelemetrySnapshot.preview
            snapshot.speedKPH = fixture.initialSpeedKph + Double(index) * fixture.speedStepKph
            let timestamp = origin.addingTimeInterval(Double(index * fixture.sampleIntervalMillis) / 1_000)
            return VideoTelemetryFrame(sample: TelemetryHistorySample(snapshot: snapshot, timestamp: timestamp))
        }
        let center = VideoOverlayPosition(x: 0.5, y: 0.5)
        let widget = VideoOverlayElement(metric: .speed, slot: .topCenter, scale: .large, landscapePosition: center)
        let hud = VideoOverlayTemplate(name: "Parity", style: .racing, elements: [widget])
        let output = FileManager.default.temporaryDirectory.appending(path: "parity-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: output) }

        let result = try await DriveVideoExporter().renderVideo(
            sourceURL: source, telemetryStart: origin.addingTimeInterval(fixture.telemetryStartSeconds),
            samples: samples, template: hud, videoStartSeconds: fixture.videoStartSeconds,
            duration: fixture.durationSeconds, outputURL: output
        )
        let exported = AVURLAsset(url: result)
        let duration = try await exported.load(.duration).seconds
        let audioTracks = try await exported.loadTracks(withMediaType: .audio)
        XCTAssertEqual(duration, fixture.durationSeconds, accuracy: 0.2)
        XCTAssertFalse(audioTracks.isEmpty)

        let attachment = XCTAttachment(contentsOfFile: result)
        attachment.name = "parity-export.mp4"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private struct ExportFixture: Decodable {
        let videoStartSeconds: Double
        let telemetryStartSeconds: Double
        let durationSeconds: Double
        let originEpochSeconds: Double
        let sampleIntervalMillis: Int
        let sampleCount: Int
        let initialSpeedKph: Double
        let speedStepKph: Double
    }
}
