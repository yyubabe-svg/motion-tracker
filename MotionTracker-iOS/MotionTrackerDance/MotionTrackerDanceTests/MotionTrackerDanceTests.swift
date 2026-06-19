import AVFoundation
import CoreGraphics
import XCTest
@testable import MotionTrackerDance

final class VideoCoordinateTransformTests: XCTestCase {
    func testAspectFitRectCentersLandscapeVideo() {
        let rect = VideoCoordinateTransform.aspectFitRect(
            videoSize: CGSize(width: 1920, height: 1080),
            in: CGSize(width: 300, height: 300)
        )

        XCTAssertEqual(rect.minX, 0, accuracy: 0.001)
        XCTAssertEqual(rect.width, 300, accuracy: 0.001)
        XCTAssertEqual(rect.height, 168.75, accuracy: 0.001)
        XCTAssertEqual(rect.midY, 150, accuracy: 0.001)
    }

    func testVisionAndViewCoordinatesRoundTrip() {
        let displayRect = CGRect(x: 20, y: 40, width: 300, height: 500)
        let visionPoint = CGPoint(x: 0.25, y: 0.75)
        let viewPoint = visionPoint.applying(
            VideoCoordinateTransform.visionToViewTransform(displayRect: displayRect)
        )

        let roundTrip = VideoCoordinateTransform.viewPointToVision(
            viewPoint,
            displayRect: displayRect
        )

        XCTAssertEqual(roundTrip?.x ?? -1, visionPoint.x, accuracy: 0.0001)
        XCTAssertEqual(roundTrip?.y ?? -1, visionPoint.y, accuracy: 0.0001)
        XCTAssertNil(VideoCoordinateTransform.viewPointToVision(
            CGPoint(x: 0, y: 0),
            displayRect: displayRect
        ))
    }
}

final class AngleCalculatorTests: XCTestCase {
    func testRightAngleInTwoDimensions() {
        let angle = AngleCalculator.angle3Points2D(
            CGPoint(x: 1, y: 0),
            CGPoint(x: 0, y: 0),
            CGPoint(x: 0, y: 1)
        )

        XCTAssertEqual(angle, 90, accuracy: 0.001)
    }

    func testMissingPostureKeypointsAreNotConvertedToZero() {
        let pose = PoseResult(
            keypoints: [],
            timestamp: 0,
            confidence: 0,
            imageWidth: 100,
            imageHeight: 100
        )

        XCTAssertTrue(AngleCalculator(use3D: false).postureMetrics(pose).isEmpty)
    }

    func testModerateConfidenceVisionPointsStillProduceAngle() {
        func point(_ name: String, _ x: CGFloat, _ y: CGFloat) -> Keypoint {
            Keypoint(
                name: name,
                x: x,
                y: y,
                z: 0,
                visibility: 0.3,
                presence: 0.3,
                worldX: nil,
                worldY: nil,
                worldZ: nil
            )
        }
        let pose = PoseResult(
            keypoints: [
                point("left_shoulder", 0, 1),
                point("left_elbow", 0, 0),
                point("left_wrist", 1, 0)
            ],
            timestamp: 0,
            confidence: 0.3,
            imageWidth: 100,
            imageHeight: 100
        )

        XCTAssertEqual(
            AngleCalculator(use3D: false).leftElbow(pose) ?? -1,
            90,
            accuracy: 0.001
        )
    }
}

final class DTWMatcherTests: XCTestCase {
    func testIdenticalSequencesHaveZeroDistanceAndFullScore() {
        let sequence: [Float] = [10, 20, 30, 40]
        let (distance, path, deviations) = DTWMatcher.dtwPath(sequence, sequence)

        XCTAssertEqual(distance, 0, accuracy: 0.001)
        XCTAssertEqual(path.first?.0, 0)
        XCTAssertEqual(path.last?.0, sequence.count - 1)
        XCTAssertTrue(deviations.allSatisfy { $0 == 0 })
        XCTAssertEqual(
            DTWMatcher.normalizeScore(distance: distance, seqLength: sequence.count),
            100,
            accuracy: 0.001
        )
    }

    func testWindowExpandsToCoverDifferentSequenceLengths() {
        let short: [Float] = [0, 10, 20]
        let long: [Float] = [0, 5, 10, 15, 20, 25]
        let (distance, path, _) = DTWMatcher.dtwPath(short, long, window: 1)

        XCTAssertTrue(distance.isFinite)
        XCTAssertFalse(path.isEmpty)
        XCTAssertTrue(path.allSatisfy {
            short.indices.contains($0.0) && long.indices.contains($0.1)
        })
    }
}

final class DanceSequenceTests: XCTestCase {
    func testMissingJointDoesNotBecomeZeroAngle() {
        var sequence = DanceSequence()
        sequence.addFrame(angles: ["left_elbow": 45], timestamp: 0)
        sequence.addFrame(angles: [:], timestamp: 1.0 / 30.0)
        sequence.addFrame(angles: ["left_elbow": 60], timestamp: 2.0 / 30.0)

        XCTAssertEqual(sequence.angleSequence(joint: "left_elbow"), [45, 60])
    }

    func testJointSamplesRetainOriginalFrameAndTimestamp() {
        var sequence = DanceSequence()
        sequence.addFrame(angles: ["left_elbow": 45], timestamp: 0)
        sequence.addFrame(angles: [:], timestamp: 1.0 / 24.0)
        sequence.addFrame(angles: ["left_elbow": 60], timestamp: 2.0 / 24.0)

        let samples = sequence.jointSamples(joint: "left_elbow")

        XCTAssertEqual(samples.map(\.frameIndex), [0, 2])
        XCTAssertEqual(samples[1].timestamp, 2.0 / 24.0, accuracy: 0.0001)
    }

    func testEmptyPoseFramesFailQualityGate() {
        var sequence = DanceSequence()
        for frame in 0..<12 {
            sequence.addFrame(angles: [:], timestamp: Double(frame) / 10)
        }

        XCTAssertFalse(sequence.quality.isReliable)
        XCTAssertFalse(sequence.quality.isUsable)
        XCTAssertEqual(sequence.quality.validFrameRatio, 0)
        XCTAssertEqual(sequence.quality.trackedJointCount, 0)
    }

    func testFourConsistentlyTrackedJointsPassQualityGate() {
        var sequence = DanceSequence()
        let joints = Array(DanceSequence.comparisonJoints.prefix(4))
        for frame in 0..<12 {
            sequence.addFrame(
                angles: Dictionary(uniqueKeysWithValues: joints.map { ($0, Float(frame)) }),
                timestamp: Double(frame) / 10
            )
        }

        XCTAssertTrue(sequence.quality.isReliable)
        XCTAssertTrue(sequence.quality.isUsable)
        XCTAssertEqual(sequence.quality.validFrameRatio, 1)
        XCTAssertEqual(sequence.quality.trackedJointCount, 4)
    }

    func testPartiallyVisiblePoseCanProduceDegradedResult() {
        var sequence = DanceSequence()
        let joints = Array(DanceSequence.comparisonJoints.prefix(2))
        for frame in 0..<10 {
            sequence.addFrame(
                angles: frame < 4
                    ? Dictionary(uniqueKeysWithValues: joints.map { ($0, Float(frame)) })
                    : [:],
                timestamp: Double(frame) / 10
            )
        }

        XCTAssertTrue(sequence.quality.isUsable)
        XCTAssertFalse(sequence.quality.isReliable)
        XCTAssertEqual(sequence.quality.trackedJointCount, 2)
    }

    func testSimulatorPoseRequestUsesCPUComputePath() {
#if targetEnvironment(simulator)
        XCTAssertTrue(PoseDetectionService.makeBodyPoseRequest().usesCPUOnly)
#endif
    }
}

final class DanceCoachTests: XCTestCase {
    private let comparisonJoints = [
        "left_elbow", "right_elbow", "left_shoulder", "right_shoulder",
        "left_knee", "right_knee", "left_hip", "right_hip"
    ]

    func testIdenticalCompletePoseKeepsFullOverallScore() {
        let sequence = makeSequence(joints: comparisonJoints)

        let result = DanceCoach().compare(reference: sequence, practice: sequence)

        XCTAssertEqual(result.overallScore, 100, accuracy: 0.001)
    }

    func testIdenticalMovementKeepsFullPowerScoreForPriorityJoints() throws {
        let sequence = makeSequence(joints: comparisonJoints)
        let result = DanceCoach().compare(reference: sequence, practice: sequence)

        for power in result.powerAnalysis.values {
            XCTAssertEqual(power.syntheticScore, 100, accuracy: 0.001)
        }

        let report = DanceCoach.generateReport(
            from: result,
            refSequence: sequence,
            pracSequence: sequence
        )
        let powerDimension = try XCTUnwrap(
            report.dimensions.first { $0.name == "发力质量" }
        )
        XCTAssertEqual(powerDimension.score, 100, accuracy: 0.001)
    }

    func testProblemSegmentSeverityUsesSharedThresholds() {
        XCTAssertEqual(ProblemSegment.Severity.classify(19.99), .good)
        XCTAssertEqual(ProblemSegment.Severity.classify(20), .ok)
        XCTAssertEqual(ProblemSegment.Severity.classify(37.99), .ok)
        XCTAssertEqual(ProblemSegment.Severity.classify(38), .bad)
    }

    func testSingleVisibleJointCannotProduceMisleadingPerfectScore() {
        let sequence = makeSequence(joints: ["left_elbow"])

        let result = DanceCoach().compare(reference: sequence, practice: sequence)

        XCTAssertEqual(result.jointScores.count, 1)
        XCTAssertLessThan(result.overallScore, 50)
    }

    func testJointMissingFromPracticeReducesOverallConfidence() {
        let reference = makeSequence(joints: comparisonJoints)
        let practice = makeSequence(joints: Array(comparisonJoints.dropLast()))

        let result = DanceCoach().compare(reference: reference, practice: practice)

        XCTAssertEqual(result.jointScores.count, 7)
        XCTAssertGreaterThan(result.overallScore, 90)
        XCTAssertLessThan(result.overallScore, 100)
    }

    func testAlignmentPathUsesSourceTimestampsAcrossFrameRates() {
        var reference = DanceSequence(name: "reference")
        var practice = DanceSequence(name: "practice")

        for frame in 0..<8 {
            reference.addFrame(
                angles: ["left_elbow": Float(frame * 10)],
                timestamp: Double(frame) / 24.0
            )
        }
        for frame in 0..<12 {
            practice.addFrame(
                angles: ["left_elbow": Float(frame) * 70.0 / 11.0],
                timestamp: Double(frame) / 60.0
            )
        }

        let result = DanceCoach().compare(reference: reference, practice: practice)

        XCTAssertEqual(result.alignmentPath.first?.refTime ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(result.alignmentPath.first?.pracTime ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(
            result.alignmentPath.last?.refTime ?? -1,
            7.0 / 24.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            result.alignmentPath.last?.pracTime ?? -1,
            11.0 / 60.0,
            accuracy: 0.0001
        )
    }

    func testPowerAndROMStayAttachedToJointNamesWhenAnotherJointIsMissing() {
        var reference = DanceSequence(name: "reference")
        var practice = DanceSequence(name: "practice")

        for frame in 0..<8 {
            let time = Double(frame) / 30.0
            reference.addFrame(
                angles: [
                    "right_elbow": Float(frame * 8),
                    "left_shoulder": Float(frame * 3)
                ],
                timestamp: time
            )
            practice.addFrame(
                angles: [
                    "right_elbow": Float(frame * 7),
                    "left_shoulder": Float(frame * 2)
                ],
                timestamp: time
            )
        }

        let result = DanceCoach().compare(reference: reference, practice: practice)

        XCTAssertNil(result.powerAnalysis["left_elbow"])
        XCTAssertNotNil(result.powerAnalysis["right_elbow"])
        XCTAssertNotNil(result.powerAnalysis["left_shoulder"])
        XCTAssertNil(result.romComparison["left_elbow"])
        XCTAssertNotNil(result.romComparison["right_elbow"])
    }

    func testMissingPoseSequenceCannotReceiveAComfortScore() {
        var emptyPoseSequence = DanceSequence()
        for frame in 0..<20 {
            emptyPoseSequence.addFrame(angles: [:], timestamp: Double(frame) / 10)
        }

        let result = DanceCoach().compare(
            reference: emptyPoseSequence,
            practice: emptyPoseSequence
        )
        let report = DanceCoach.generateReport(
            from: result,
            refSequence: emptyPoseSequence,
            pracSequence: emptyPoseSequence
        )

        XCTAssertEqual(result.overallScore, 0)
        XCTAssertEqual(report.overallScore, 0)
    }

    func testJointDeviationUsesRealTimestampsForProblemSegment() {
        let info = JointScoreInfo(
            distance: 60,
            score: 70,
            perFrameDeviation: [10, 20, 40, 80],
            practiceFrameIndices: [0, 1, 2, 3],
            practiceTimestamps: [0, 0.1, 0.2, 0.3]
        )

        XCTAssertEqual(
            info.averageDeviation(from: 0.1, to: 0.2) ?? -1,
            30,
            accuracy: 0.001
        )
    }

    func testComparisonVideoUsesAlignmentSamplingInterval() {
        let path = (0..<5).map { index in
            AlignmentPair(
                ref: index,
                prac: index,
                refTime: Double(index) / 10,
                pracTime: Double(index) / 10
            )
        }

        XCTAssertEqual(
            ComparisonVideoComposer.alignmentSampleDuration(path),
            0.1,
            accuracy: 0.0001
        )
    }

    private func makeSequence(joints: [String]) -> DanceSequence {
        var sequence = DanceSequence()
        for frame in 0..<8 {
            sequence.addFrame(
                angles: Dictionary(uniqueKeysWithValues: joints.map {
                    ($0, Float(frame * 8))
                }),
                timestamp: Double(frame) / 30
            )
        }
        return sequence
    }
}

final class SinglePersonClipConfigurationTests: XCTestCase {
    func testOutputRatioPresetsMatchProductUseCases() {
        let sourceAspect = 16.0 / 9.0

        XCTAssertEqual(
            TrackingAreaOption.original.outputAspect(sourceAspect: sourceAspect),
            sourceAspect,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            TrackingAreaOption.vertical.outputAspect(sourceAspect: sourceAspect),
            9.0 / 16.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            TrackingAreaOption.square.outputAspect(sourceAspect: sourceAspect),
            1,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            TrackingAreaOption.closeUp.outputAspect(sourceAspect: sourceAspect),
            9.0 / 16.0,
            accuracy: 0.0001
        )
    }

    func testCustomTargetRoleFallsBackWhenNameIsBlank() {
        XCTAssertEqual(
            ClipTargetRole.student.displayName(customName: ""),
            "练习者"
        )
        XCTAssertEqual(
            ClipTargetRole.coach.displayName(customName: ""),
            "教练"
        )
        XCTAssertEqual(
            ClipTargetRole.custom.displayName(customName: "  红衣舞者  "),
            "红衣舞者"
        )
        XCTAssertEqual(
            ClipTargetRole.custom.displayName(customName: "   "),
            "人物"
        )
    }

    func testCropRectStaysInsideNormalizedBoundsNearEdges() {
        let edgeBoxes = [
            CGRect(x: 0.0, y: 0.0, width: 0.18, height: 0.44),
            CGRect(x: 0.82, y: 0.0, width: 0.18, height: 0.44),
            CGRect(x: 0.0, y: 0.56, width: 0.18, height: 0.44),
            CGRect(x: 0.82, y: 0.56, width: 0.18, height: 0.44)
        ]

        for box in edgeBoxes {
            let crop = ClipCropMath.safeCropRect(
                around: box,
                normalizedTargetAspect: (9.0 / 16.0) / (16.0 / 9.0),
                safetyScale: TrackingAreaOption.vertical.safetyScale
            )

            XCTAssertGreaterThanOrEqual(crop.minX, 0)
            XCTAssertGreaterThanOrEqual(crop.minY, 0)
            XCTAssertLessThanOrEqual(crop.maxX, 1)
            XCTAssertLessThanOrEqual(crop.maxY, 1)
            XCTAssertGreaterThan(crop.width, 0)
            XCTAssertGreaterThan(crop.height, 0)
        }
    }

    func testLockedCameraProducesMoreStableCropsThanFollowMode() {
        let boxes = [
            CGRect(x: 0.10, y: 0.20, width: 0.18, height: 0.48),
            CGRect(x: 0.20, y: 0.20, width: 0.18, height: 0.48),
            CGRect(x: 0.36, y: 0.20, width: 0.18, height: 0.48),
            CGRect(x: 0.56, y: 0.20, width: 0.18, height: 0.48)
        ]
        let locked = ClipCropMath.stabilizedCropRects(
            boundingBoxes: boxes,
            orientedSize: CGSize(width: 1920, height: 1080),
            targetAspect: 9.0 / 16.0,
            safetyScale: TrackingAreaOption.vertical.safetyScale,
            cameraMotion: .locked
        )
        let follow = ClipCropMath.stabilizedCropRects(
            boundingBoxes: boxes,
            orientedSize: CGSize(width: 1920, height: 1080),
            targetAspect: 9.0 / 16.0,
            safetyScale: TrackingAreaOption.vertical.safetyScale,
            cameraMotion: .follow
        )

        XCTAssertEqual(Set(locked.map { rounded($0.midX) }).count, 1)
        XCTAssertGreaterThan(Set(follow.map { rounded($0.midX) }).count, 1)
    }

    @MainActor
    func testResetSelectionKeepsExistingClipResultsForSameVideo() {
        let processor = VideoProcessor()
        let result = makeClipResult(label: "练习者")
        processor.seedClipResultForTesting(result)

        processor.resetSelectionForCurrentVideo()

        XCTAssertEqual(processor.clipResults.count, 1)
        XCTAssertEqual(processor.clipResults.first?.targetLabel, "练习者")
        XCTAssertNil(processor.clipResult)
    }

    private func rounded(_ value: CGFloat) -> Int {
        Int((value * 10_000).rounded())
    }

    private func makeClipResult(label: String) -> SinglePersonClipResult {
        let url = TemporaryFileStore.makeURL(
            prefix: "clip_test",
            fileExtension: "mp4"
        )
        return SinglePersonClipResult(
            id: UUID(),
            targetLabel: label,
            outputPresetLabel: "9:16",
            cameraMotionLabel: "轻跟随",
            asset: AVAsset(url: url),
            outputURL: url,
            sourceFrameCount: 10,
            keptFrameCount: 8,
            removedFrameCount: 2,
            sourceDuration: 1,
            outputDuration: 0.8,
            outputSize: CGSize(width: 720, height: 1280)
        )
    }
}

final class HistoryStoreTests: XCTestCase {
    @MainActor
    func testDeletingHistoryItemAlsoDeletesCachedVideo() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("history_store_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceURL = root.appendingPathComponent("source.mp4")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 128).write(to: sourceURL)

        let store = HistoryStore(supportDirectory: root.appendingPathComponent("Support"))
        let result = DanceCoach().compare(reference: DanceSequence(), practice: DanceSequence())
        let report = DanceCoach.generateReport(
            from: result,
            refSequence: DanceSequence(),
            pracSequence: DanceSequence()
        )
        await store.save(result, report: report, practiceVideo: AVAsset(url: sourceURL))

        let item = try XCTUnwrap(store.items.first)
        let cachedPath = try XCTUnwrap(item.practiceVideoPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachedPath))

        store.delete(item)

        XCTAssertTrue(store.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cachedPath))
    }

    @MainActor
    func testInitializationRemovesUnreferencedVideo() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("history_orphan_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let orphanURL = root
            .appendingPathComponent("Videos", isDirectory: true)
            .appendingPathComponent("orphan.mp4")
        try FileManager.default.createDirectory(
            at: orphanURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(repeating: 1, count: 64).write(to: orphanURL)

        _ = HistoryStore(supportDirectory: root)

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
    }
}

final class VideoImportPolicyTests: XCTestCase {
    func testAcceptsValidFiveMinuteVideoBoundary() {
        XCTAssertNoThrow(try VideoImportPolicy.validate(
            duration: VideoImportPolicy.maximumDuration,
            fileSize: VideoImportPolicy.maximumFileSize,
            hasVideoTrack: true
        ))
    }

    func testRejectsVideoLongerThanLimit() {
        XCTAssertThrowsError(try VideoImportPolicy.validate(
            duration: VideoImportPolicy.maximumDuration + 0.1,
            fileSize: nil,
            hasVideoTrack: true
        )) { error in
            XCTAssertEqual(error as? VideoImportError, .tooLong(maximumMinutes: 5))
        }
    }

    func testRejectsOversizedOrTracklessVideo() {
        XCTAssertThrowsError(try VideoImportPolicy.validate(
            duration: 30,
            fileSize: VideoImportPolicy.maximumFileSize + 1,
            hasVideoTrack: true
        ))
        XCTAssertThrowsError(try VideoImportPolicy.validate(
            duration: 30,
            fileSize: nil,
            hasVideoTrack: false
        ))
    }
}
