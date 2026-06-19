import AVFoundation
import CoreVideo
import XCTest
@testable import MotionTrackerDance

final class SyntheticVideoRegressionTests: XCTestCase {
    func testGeneratedFixturesPreserve24And60FPS() async throws {
        let video24 = try await makeVideo(fps: 24, rotated: false)
        let video60 = try await makeVideo(fps: 60, rotated: false)

        let tracks24 = try await AVURLAsset(url: video24).load(.tracks)
        let tracks60 = try await AVURLAsset(url: video60).load(.tracks)
        let track24 = try XCTUnwrap(tracks24.first)
        let track60 = try XCTUnwrap(tracks60.first)
        let frameRate24 = try await track24.load(.nominalFrameRate)
        let frameRate60 = try await track60.load(.nominalFrameRate)

        XCTAssertEqual(frameRate24, 24, accuracy: 0.5)
        XCTAssertEqual(frameRate60, 60, accuracy: 0.5)
    }

    func testGeneratedPortraitFixtureCarriesRotationTransform() async throws {
        let url = try await makeVideo(fps: 30, rotated: true)
        let tracks = try await AVURLAsset(url: url).load(.tracks)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let oriented = applyTransform(to: size, with: transform)

        XCTAssertGreaterThan(oriented.height, oriented.width)
    }

    func testPoseExtractionCapsAnalysisNearTenFramesPerSecond() async throws {
        let url = try await makeVideo(fps: 60, rotated: false)
        let sequence = try await PoseFrameExtractionService(
            poseDetector: { _ in nil }
        ).extractPoseFrames(from: AVURLAsset(url: url))

        XCTAssertGreaterThanOrEqual(sequence.count, 9)
        XCTAssertLessThanOrEqual(sequence.count, 11)
    }

    func testPoseExtractionStopsAfterRepeatedVisionSetupFailure() async throws {
        struct StubVisionError: LocalizedError {
            var errorDescription: String? { "model unavailable" }
        }

        let url = try await makeVideo(fps: 30, rotated: false)
        var attempts = 0
        let service = PoseFrameExtractionService { _ in
            attempts += 1
            throw StubVisionError()
        }

        do {
            _ = try await service.extractPoseFrames(
                from: AVURLAsset(url: url),
                label: "测试视频"
            )
            XCTFail("Expected repeated Vision failures to stop extraction")
        } catch let error as ProcessingError {
            guard case .poseDetectionFailed(let label, let detail) = error else {
                return XCTFail("Unexpected processing error: \(error)")
            }
            XCTAssertEqual(label, "测试视频")
            XCTAssertEqual(detail, "model unavailable")
            XCTAssertEqual(attempts, 3)
        }
    }

    func testCrossingCandidatesKeepTheMostContinuousTrack() {
        let previous = CGRect(x: 0.15, y: 0.2, width: 0.2, height: 0.5)
        let continuing = CGRect(x: 0.20, y: 0.2, width: 0.2, height: 0.5)
        let crossingPerson = CGRect(x: 0.48, y: 0.2, width: 0.2, height: 0.5)

        XCTAssertEqual(
            bestMatchingBox(
                previous: previous,
                candidates: [crossingPerson, continuing],
                minimumIoU: 0.2
            ),
            continuing
        )
    }

    func testOcclusionWithoutOverlapDoesNotSwitchIdentity() {
        let previous = CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.5)
        let unrelated = CGRect(x: 0.7, y: 0.2, width: 0.2, height: 0.5)

        XCTAssertNil(bestMatchingBox(
            previous: previous,
            candidates: [unrelated],
            minimumIoU: 0.2
        ))
    }

    func testExporterRelocationPrefersSpatialContinuityOverConfidence() {
        let previous = CGRect(x: 0.15, y: 0.2, width: 0.2, height: 0.5)
        let continuing = PersonRelocationCandidate(
            boundingBox: CGRect(x: 0.20, y: 0.2, width: 0.2, height: 0.5),
            confidence: 0.55
        )
        let crossingPerson = PersonRelocationCandidate(
            boundingBox: CGRect(x: 0.48, y: 0.2, width: 0.2, height: 0.5),
            confidence: 0.99
        )

        XCTAssertEqual(
            PersonRelocationMatcher.bestMatch(
                previous: previous,
                candidates: [crossingPerson, continuing]
            ),
            continuing
        )
    }

    func testExporterRelocationRejectsDistantPersonAfterOcclusion() {
        let previous = CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.5)
        let unrelated = PersonRelocationCandidate(
            boundingBox: CGRect(x: 0.7, y: 0.2, width: 0.2, height: 0.5),
            confidence: 0.99
        )

        XCTAssertNil(PersonRelocationMatcher.bestMatch(
            previous: previous,
            candidates: [unrelated]
        ))
    }

    private func makeVideo(fps: Int32, rotated: Bool) async throws -> URL {
        let url = TemporaryFileStore.makeURL(
            prefix: "fixture_\(fps)",
            fileExtension: "mov"
        )
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 160,
            AVVideoHeightKey: 90
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        if rotated {
            input.transform = CGAffineTransform(
                translationX: 90,
                y: 0
            ).rotated(by: .pi / 2)
        }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String:
                    kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 160,
                kCVPixelBufferHeightKey as String: 90
            ]
        )
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<Int(fps) {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(1))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(
                nil,
                160,
                90,
                kCVPixelFormatType_32BGRA,
                nil,
                &buffer
            )
            let pixelBuffer = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                memset(base, frame % 2 == 0 ? 40 : 180, CVPixelBufferGetDataSize(pixelBuffer))
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            XCTAssertTrue(adaptor.append(
                pixelBuffer,
                withPresentationTime: CMTime(value: Int64(frame), timescale: fps)
            ))
        }

        input.markAsFinished()
        let completion = expectation(description: "video fixture finished")
        writer.finishWriting { completion.fulfill() }
        await fulfillment(of: [completion], timeout: 10)
        XCTAssertEqual(writer.status, .completed, writer.error?.localizedDescription ?? "")
        return url
    }
}
