@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreVideo
import Foundation
import ImageIO
import Vision

struct SinglePersonClipProgress: Sendable {
    enum Stage: Sendable {
        case tracking
        case composing
        case exporting
    }

    let stage: Stage
    let fraction: Double
    let message: String
}

struct SinglePersonClipResult: Identifiable {
    let id: UUID
    let targetLabel: String
    let outputPresetLabel: String
    let cameraMotionLabel: String
    let asset: AVAsset
    let outputURL: URL
    let sourceFrameCount: Int
    let keptFrameCount: Int
    let removedFrameCount: Int
    let sourceDuration: TimeInterval
    let outputDuration: TimeInterval
    let outputSize: CGSize
}

struct PersonRelocationCandidate: Equatable, Sendable {
    let boundingBox: CGRect
    let confidence: Float
}

enum PersonRelocationMatcher {
    static func bestMatch(
        previous: CGRect,
        candidates: [PersonRelocationCandidate]
    ) -> PersonRelocationCandidate? {
        let horizontalRadius = max(0.16, previous.width * 1.4)
        let verticalRadius = max(0.12, previous.height * 0.45)

        let scoredCandidates: [(
            candidate: PersonRelocationCandidate,
            score: CGFloat
        )] = candidates.compactMap { candidate in
            let box = candidate.boundingBox
            guard box.width >= 0.03, box.height >= 0.07 else { return nil }

            let overlap = intersectionOverUnion(previous, box)
            let horizontalDistance = abs(box.midX - previous.midX)
            let verticalDistance = abs(box.midY - previous.midY)
            guard overlap >= 0.04 || (
                horizontalDistance <= horizontalRadius
                    && verticalDistance <= verticalRadius
            ) else {
                return nil
            }

            let centerDistance = hypot(horizontalDistance, verticalDistance)
            let score =
                overlap * 2.5
                - centerDistance
                + CGFloat(candidate.confidence) * 0.25
            return (candidate: candidate, score: score)
        }

        return scoredCandidates.max(by: { $0.score < $1.score })?.candidate
    }

    private static func intersectionOverUnion(
        _ lhs: CGRect,
        _ rhs: CGRect
    ) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, !intersection.isEmpty else { return 0 }
        let intersectionArea = intersection.width * intersection.height
        let union =
            lhs.width * lhs.height
            + rhs.width * rhs.height
            - intersectionArea
        return union > 0 ? intersectionArea / union : 0
    }
}

enum ClipCropMath {
    static func safeCropRect(
        around boundingBox: CGRect,
        normalizedTargetAspect: CGFloat,
        safetyScale: CGFloat
    ) -> CGRect {
        var width = boundingBox.width * safetyScale
        var height = boundingBox.height * safetyScale

        if width / height > normalizedTargetAspect {
            height = width / normalizedTargetAspect
        } else {
            width = height * normalizedTargetAspect
        }

        if width > 1 {
            width = 1
            height = width / normalizedTargetAspect
        }
        if height > 1 {
            height = 1
            width = height * normalizedTargetAspect
        }

        let x = min(max(boundingBox.midX - width / 2, 0), 1 - width)
        let y = min(max(boundingBox.midY - height / 2, 0), 1 - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func stabilizedCropRects(
        boundingBoxes: [CGRect],
        orientedSize: CGSize,
        targetAspect: CGFloat,
        safetyScale: CGFloat,
        cameraMotion: CameraMotionOption
    ) -> [CGRect] {
        let normalizedTargetAspect =
            targetAspect / (orientedSize.width / orientedSize.height)
        let rawCrops = boundingBoxes.map {
            safeCropRect(
                around: $0,
                normalizedTargetAspect: normalizedTargetAspect,
                safetyScale: safetyScale
            )
        }

        guard let first = rawCrops.first else { return [] }
        if cameraMotion == .locked {
            let sortedMidX = rawCrops.map(\.midX).sorted()
            let sortedMidY = rawCrops.map(\.midY).sorted()
            let sortedWidth = rawCrops.map(\.width).sorted()
            let sortedHeight = rawCrops.map(\.height).sorted()
            let index = rawCrops.count / 2
            return Array(
                repeating: clampedCropRect(
                    centerX: sortedMidX[index],
                    centerY: sortedMidY[index],
                    width: sortedWidth[index],
                    height: sortedHeight[index]
                ),
                count: rawCrops.count
            )
        }

        var smoothed = first
        return rawCrops.map { crop in
            smoothed = smooth(
                previous: smoothed,
                current: crop,
                alpha: cameraMotion.exportAlpha
            )
            return smoothed
        }
    }

    private static func clampedCropRect(
        centerX: CGFloat,
        centerY: CGFloat,
        width: CGFloat,
        height: CGFloat
    ) -> CGRect {
        let clampedWidth = min(max(width, 0.001), 1)
        let clampedHeight = min(max(height, 0.001), 1)
        let x = min(max(centerX - clampedWidth / 2, 0), 1 - clampedWidth)
        let y = min(max(centerY - clampedHeight / 2, 0), 1 - clampedHeight)
        return CGRect(x: x, y: y, width: clampedWidth, height: clampedHeight)
    }

    private static func smooth(
        previous: CGRect,
        current: CGRect,
        alpha: CGFloat
    ) -> CGRect {
        CGRect(
            x: previous.minX + (current.minX - previous.minX) * alpha,
            y: previous.minY + (current.minY - previous.minY) * alpha,
            width: previous.width + (current.width - previous.width) * alpha,
            height: previous.height + (current.height - previous.height) * alpha
        )
    }
}

private struct OfflineTrackedFrame: Sendable {
    let sourceTime: CMTime
    let boundingBox: CGRect
    let confidence: Float
    let isValid: Bool
}

private struct OutputTrackedFrame {
    let outputTime: CMTime
    let boundingBox: CGRect
}

private struct ClipMetadata: @unchecked Sendable {
    let asset: AVAsset
    let videoTrack: AVAssetTrack
    let audioTrack: AVAssetTrack?
    let duration: CMTime
    let naturalSize: CGSize
    let preferredTransform: CGAffineTransform
    let orientedSize: CGSize
    let fps: Float
    let orientation: CGImagePropertyOrientation
}

private struct ExportSessionBox: @unchecked Sendable {
    let session: AVAssetExportSession
}

/// Offline engine for Step 3 of the single-person workflow.
///
/// The engine has two passes:
/// 1. Read every source frame and follow the selected dancer with
///    `VNTrackObjectRequest`. Low-confidence, occluded, or off-screen frames
///    are marked invalid.
/// 2. Concatenate only valid source ranges, then apply one transform per
///    output frame. Each crop contains the person's box plus a 1.2x safety
///    margin and uses one stable aspect ratio for the whole MP4.
final class SinglePersonClipExporter: @unchecked Sendable {
    typealias ProgressHandler = @Sendable (SinglePersonClipProgress) -> Void

    func export(
        asset: AVAsset,
        initialBoundingBox: CGRect,
        selectedAt selectedSeconds: Double,
        targetLabel: String,
        outputPresetLabel: String,
        outputAspect: CGFloat,
        safetyScale: CGFloat,
        cameraMotion: CameraMotionOption,
        progress: @escaping ProgressHandler
    ) async throws -> SinglePersonClipResult {
        let metadata = try await loadMetadata(for: asset)
        try Task.checkCancellation()

        let startSeconds = min(
            max(selectedSeconds, 0),
            max(metadata.duration.seconds - 0.05, 0)
        )

        let trackedFrames = try await trackFrames(
            metadata: metadata,
            initialBoundingBox: initialBoundingBox,
            startSeconds: startSeconds,
            progress: progress
        )
        try Task.checkCancellation()

        guard trackedFrames.contains(where: \.isValid) else {
            throw SinglePersonClipError.noValidFrames
        }

        progress(SinglePersonClipProgress(
            stage: .composing,
            fraction: 0.72,
            message: "正在剔除遮挡和离屏画面..."
        ))

        return try await composeAndExport(
            metadata: metadata,
            trackedFrames: trackedFrames,
            startSeconds: startSeconds,
            targetLabel: targetLabel,
            outputPresetLabel: outputPresetLabel,
            outputAspect: outputAspect,
            safetyScale: safetyScale,
            cameraMotion: cameraMotion,
            progress: progress
        )
    }

    private func loadMetadata(for asset: AVAsset) async throws -> ClipMetadata {
        guard let videoTrack = try await asset.load(.tracks)
            .first(where: { $0.mediaType == .video }) else {
            throw SinglePersonClipError.noVideoTrack
        }

        let tracks = try await asset.load(.tracks)
        let audioTrack = tracks.first(where: { $0.mediaType == .audio })
        let duration = try await asset.load(.duration)
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let nominalFPS = try await videoTrack.load(.nominalFrameRate)
        let fps = nominalFPS > 0 ? nominalFPS : 30
        let transformedRect = CGRect(
            origin: .zero,
            size: naturalSize
        ).applying(preferredTransform)

        return ClipMetadata(
            asset: asset,
            videoTrack: videoTrack,
            audioTrack: audioTrack,
            duration: duration,
            naturalSize: naturalSize,
            preferredTransform: preferredTransform,
            orientedSize: CGSize(
                width: abs(transformedRect.width),
                height: abs(transformedRect.height)
            ),
            fps: fps,
            orientation: Self.visionOrientation(for: preferredTransform)
        )
    }

    private func trackFrames(
        metadata: ClipMetadata,
        initialBoundingBox: CGRect,
        startSeconds: Double,
        progress: @escaping ProgressHandler
    ) async throws -> [OfflineTrackedFrame] {
        let task = Task.detached(priority: .userInitiated) {
            try self.performTracking(
                metadata: metadata,
                initialBoundingBox: initialBoundingBox,
                startSeconds: startSeconds,
                progress: progress
            )
        }

        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performTracking(
        metadata: ClipMetadata,
        initialBoundingBox: CGRect,
        startSeconds: Double,
        progress: @escaping ProgressHandler
    ) throws -> [OfflineTrackedFrame] {
        try Task.checkCancellation()
        let totalEstimatedFrames = max(
            1,
            Int(metadata.duration.seconds * Double(metadata.fps))
        )
        var frames = try performBackwardTracking(
            metadata: metadata,
            initialBoundingBox: initialBoundingBox,
            startSeconds: startSeconds,
            totalEstimatedFrames: totalEstimatedFrames,
            progress: progress
        )
        try Task.checkCancellation()

        let reader = try AVAssetReader(asset: metadata.asset)
        let output = AVAssetReaderTrackOutput(
            track: metadata.videoTrack,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String:
                    kCVPixelFormatType_32BGRA
            ]
        )
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw SinglePersonClipError.readerFailed
        }
        reader.add(output)

        let startTime = CMTime(seconds: startSeconds, preferredTimescale: 600)
        reader.timeRange = CMTimeRange(
            start: startTime,
            duration: CMTimeSubtract(metadata.duration, startTime)
        )
        guard reader.startReading() else {
            throw reader.error ?? SinglePersonClipError.readerFailed
        }

        defer {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }

        frames.reserveCapacity(totalEstimatedFrames)

        var sequenceHandler = VNSequenceRequestHandler()
        var trackingRequest = Self.makeTrackingRequest(initialBoundingBox)
        var lastBoundingBox = initialBoundingBox
        var smoothedBoundingBox = initialBoundingBox
        var consecutiveMisses = 0
        var forwardFrameIndex = 0

        while reader.status == .reading,
              let sampleBuffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            autoreleasepool {
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                    return
                }

                let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                var boundingBox = lastBoundingBox
                var confidence: Float = forwardFrameIndex == 0 ? 1 : 0
                var valid = forwardFrameIndex == 0

                if forwardFrameIndex > 0 {
                    do {
                        try sequenceHandler.perform(
                            [trackingRequest],
                            on: pixelBuffer,
                            orientation: metadata.orientation
                        )

                        if let observation =
                            trackingRequest.results?.first as? VNDetectedObjectObservation {
                            boundingBox = observation.boundingBox
                            confidence = observation.confidence
                            trackingRequest.inputObservation = observation
                            valid = Self.isUsable(
                                boundingBox: boundingBox,
                                confidence: confidence
                            )
                        }
                    } catch {
                        valid = false
                    }
                }

                // Periodic human detection limits long-term tracker drift.
                // It also gives the tracker a chance to recover after a short
                // occlusion, while preserving identity by matching near the
                // target's last known position.
                let shouldValidate = forwardFrameIndex % 15 == 0 || !valid
                if shouldValidate,
                   let relocated = Self.relocatePerson(
                    in: pixelBuffer,
                    orientation: metadata.orientation,
                    near: lastBoundingBox
                   ) {
                    boundingBox = relocated.boundingBox
                    confidence = relocated.confidence
                    valid = Self.isUsable(
                        boundingBox: boundingBox,
                        confidence: confidence
                    )
                    sequenceHandler = VNSequenceRequestHandler()
                    trackingRequest = Self.makeTrackingRequest(boundingBox)
                }

                if valid {
                    consecutiveMisses = 0
                    smoothedBoundingBox = Self.smooth(
                        previous: smoothedBoundingBox,
                        current: boundingBox,
                        alpha: 0.16
                    )
                    lastBoundingBox = smoothedBoundingBox
                } else {
                    consecutiveMisses += 1
                }

                frames.append(OfflineTrackedFrame(
                    sourceTime: presentationTime,
                    boundingBox: valid ? smoothedBoundingBox : lastBoundingBox,
                    confidence: confidence,
                    isValid: valid
                ))

                forwardFrameIndex += 1
                if frames.count % 8 == 0 {
                    let localFraction = min(
                        Double(frames.count) / Double(totalEstimatedFrames),
                        1
                    )
                    progress(SinglePersonClipProgress(
                        stage: .tracking,
                        fraction: localFraction * 0.7,
                        message: consecutiveMisses > 0
                            ? "目标暂时被遮挡，正在继续查找..."
                            : "正在逐帧追踪目标人物..."
                    ))
                }
            }
        }

        if reader.status == .failed {
            throw reader.error ?? SinglePersonClipError.readerFailed
        }
        return Self.normalizedFrames(frames, fps: metadata.fps)
    }

    /// `VNTrackObjectRequest` can consume a temporally reversed image
    /// sequence. This pass covers the part before the user's selection time,
    /// so selecting a person from the timeline still exports the whole video.
    private func performBackwardTracking(
        metadata: ClipMetadata,
        initialBoundingBox: CGRect,
        startSeconds: Double,
        totalEstimatedFrames: Int,
        progress: @escaping ProgressHandler
    ) throws -> [OfflineTrackedFrame] {
        let lastFrameIndex =
            Int(floor(startSeconds * Double(metadata.fps))) - 1
        guard lastFrameIndex >= 0 else { return [] }

        let generator = AVAssetImageGenerator(asset: metadata.asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        var sequenceHandler = VNSequenceRequestHandler()
        var trackingRequest = Self.makeTrackingRequest(initialBoundingBox)
        var lastBoundingBox = initialBoundingBox
        var smoothedBoundingBox = initialBoundingBox
        var reversedFrames: [OfflineTrackedFrame] = []
        reversedFrames.reserveCapacity(lastFrameIndex + 1)

        for frameIndex in stride(from: lastFrameIndex, through: 0, by: -1) {
            try Task.checkCancellation()
            let seconds = Double(frameIndex) / Double(metadata.fps)
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            guard let image = try? generator.copyCGImage(
                at: time,
                actualTime: nil
            ) else {
                reversedFrames.append(OfflineTrackedFrame(
                    sourceTime: time,
                    boundingBox: lastBoundingBox,
                    confidence: 0,
                    isValid: false
                ))
                continue
            }

            var boundingBox = lastBoundingBox
            var confidence: Float = 0
            var valid = false
            do {
                try sequenceHandler.perform([trackingRequest], on: image)
                if let observation =
                    trackingRequest.results?.first as? VNDetectedObjectObservation {
                    boundingBox = observation.boundingBox
                    confidence = observation.confidence
                    trackingRequest.inputObservation = observation
                    valid = Self.isUsable(
                        boundingBox: boundingBox,
                        confidence: confidence
                    )
                }
            } catch {
                valid = false
            }

            if frameIndex % 15 == 0 || !valid,
               let relocated = Self.relocatePerson(
                in: image,
                near: lastBoundingBox
               ) {
                boundingBox = relocated.boundingBox
                confidence = relocated.confidence
                valid = Self.isUsable(
                    boundingBox: boundingBox,
                    confidence: confidence
                )
                sequenceHandler = VNSequenceRequestHandler()
                trackingRequest = Self.makeTrackingRequest(boundingBox)
            }

            if valid {
                smoothedBoundingBox = Self.smooth(
                    previous: smoothedBoundingBox,
                    current: boundingBox,
                    alpha: 0.16
                )
                lastBoundingBox = smoothedBoundingBox
            }
            reversedFrames.append(OfflineTrackedFrame(
                sourceTime: time,
                boundingBox: valid ? smoothedBoundingBox : lastBoundingBox,
                confidence: confidence,
                isValid: valid
            ))

            if reversedFrames.count % 8 == 0 {
                progress(SinglePersonClipProgress(
                    stage: .tracking,
                    fraction:
                        Double(reversedFrames.count) /
                        Double(totalEstimatedFrames) * 0.7,
                    message: "正在向前回溯目标人物..."
                ))
            }
        }
        return reversedFrames.reversed()
    }

    private func composeAndExport(
        metadata: ClipMetadata,
        trackedFrames: [OfflineTrackedFrame],
        startSeconds: Double,
        targetLabel: String,
        outputPresetLabel: String,
        outputAspect: CGFloat,
        safetyScale: CGFloat,
        cameraMotion: CameraMotionOption,
        progress: @escaping ProgressHandler
    ) async throws -> SinglePersonClipResult {
        try Task.checkCancellation()
        let frameDuration = CMTime(
            value: 1,
            timescale: CMTimeScale(max(1, Int32(round(metadata.fps))))
        )
        let validRuns = Self.validFrameRuns(
            trackedFrames,
            frameDuration: frameDuration
        )
        let composition = AVMutableComposition()

        guard let compositionVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw SinglePersonClipError.compositionFailed
        }

        let compositionAudioTrack = metadata.audioTrack.flatMap { _ in
            composition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
            )
        }

        var outputCursor = CMTime.zero
        var outputFrames: [OutputTrackedFrame] = []

        for run in validRuns {
            try Task.checkCancellation()
            guard let first = run.first, let last = run.last else { continue }
            let sourceStart = first.sourceTime
            let unclampedEnd = CMTimeAdd(last.sourceTime, frameDuration)
            let sourceEnd = CMTimeMinimum(unclampedEnd, metadata.duration)
            let sourceRange = CMTimeRange(
                start: sourceStart,
                duration: CMTimeSubtract(sourceEnd, sourceStart)
            )
            guard sourceRange.duration > .zero else { continue }

            try compositionVideoTrack.insertTimeRange(
                sourceRange,
                of: metadata.videoTrack,
                at: outputCursor
            )

            if let sourceAudio = metadata.audioTrack,
               let compositionAudioTrack {
                try? compositionAudioTrack.insertTimeRange(
                    sourceRange,
                    of: sourceAudio,
                    at: outputCursor
                )
            }

            for frame in run {
                outputFrames.append(OutputTrackedFrame(
                    outputTime: CMTimeAdd(
                        outputCursor,
                        CMTimeSubtract(frame.sourceTime, sourceStart)
                    ),
                    boundingBox: frame.boundingBox
                ))
            }
            outputCursor = CMTimeAdd(outputCursor, sourceRange.duration)
        }

        guard !outputFrames.isEmpty, outputCursor > .zero else {
            throw SinglePersonClipError.noValidFrames
        }

        let targetAspect = Self.stablePersonAspect(
            frames: outputFrames,
            sourceAspect: metadata.orientedSize.width / metadata.orientedSize.height,
            requestedAspect: outputAspect
        )
        let outputSize = Self.outputSize(
            sourceSize: metadata.orientedSize,
            aspect: targetAspect
        )
        let normalizedPreferredTransform = Self.normalizedTransform(
            metadata.preferredTransform,
            naturalSize: metadata.naturalSize
        )

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = outputSize
        videoComposition.frameDuration = frameDuration
        videoComposition.instructions = Self.makeInstructions(
            frames: outputFrames,
            compositionTrack: compositionVideoTrack,
            outputDuration: outputCursor,
            frameDuration: frameDuration,
            orientedSize: metadata.orientedSize,
            outputSize: outputSize,
            normalizedPreferredTransform: normalizedPreferredTransform,
            targetAspect: targetAspect,
            safetyScale: safetyScale,
            cameraMotion: cameraMotion
        )

        let outputURL = TemporaryFileStore.makeURL(prefix: "clip", fileExtension: "mp4")
        guard let exportSession = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            throw SinglePersonClipError.exportFailed
        }
        exportSession.outputURL = outputURL
        exportSession.outputFileType = .mp4
        exportSession.videoComposition = videoComposition
        exportSession.shouldOptimizeForNetworkUse = true

        let sessionBox = ExportSessionBox(session: exportSession)
        let progressTask = Task {
            while !Task.isCancelled {
                let exportProgress = Double(sessionBox.session.progress)
                progress(SinglePersonClipProgress(
                    stage: .exporting,
                    fraction: 0.78 + exportProgress * 0.22,
                    message: "正在生成单人 MP4..."
                ))
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }

        defer { progressTask.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                sessionBox.session.exportAsynchronously {
                    switch sessionBox.session.status {
                    case .completed:
                        continuation.resume()
                    case .cancelled:
                        continuation.resume(throwing: CancellationError())
                    case .failed:
                        continuation.resume(
                            throwing: sessionBox.session.error ??
                                SinglePersonClipError.exportFailed
                        )
                    default:
                        continuation.resume(
                            throwing: SinglePersonClipError.exportFailed
                        )
                    }
                }
            }
        } onCancel: {
            sessionBox.session.cancelExport()
        }

        try Task.checkCancellation()
        let keptFrames = trackedFrames.filter(\.isValid).count
        let sourceRangeDuration = max(
            metadata.duration.seconds - startSeconds,
            0
        )
        progress(SinglePersonClipProgress(
            stage: .exporting,
            fraction: 1,
            message: "单人视频剪辑完成"
        ))

        return SinglePersonClipResult(
            id: UUID(),
            targetLabel: targetLabel,
            outputPresetLabel: outputPresetLabel,
            cameraMotionLabel: cameraMotion.title,
            asset: AVAsset(url: outputURL),
            outputURL: outputURL,
            sourceFrameCount: trackedFrames.count,
            keptFrameCount: keptFrames,
            removedFrameCount: trackedFrames.count - keptFrames,
            sourceDuration: sourceRangeDuration,
            outputDuration: outputCursor.seconds,
            outputSize: outputSize
        )
    }

    private static func makeTrackingRequest(
        _ boundingBox: CGRect
    ) -> VNTrackObjectRequest {
        let observation = VNDetectedObjectObservation(boundingBox: boundingBox)
        let request = VNTrackObjectRequest(
            detectedObjectObservation: observation
        )
        request.trackingLevel = .accurate
        request.isLastFrame = false
#if targetEnvironment(simulator)
        request.usesCPUOnly = true
#endif
        return request
    }

    private static func relocatePerson(
        in pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        near lastBoundingBox: CGRect
    ) -> (boundingBox: CGRect, confidence: Float)? {
        let revisions = [
            VNDetectHumanRectanglesRequestRevision2,
            VNDetectHumanRectanglesRequestRevision1
        ]

        for revision in revisions {
            let request = VNDetectHumanRectanglesRequest()
            request.revision = revision
            request.upperBodyOnly =
                revision == VNDetectHumanRectanglesRequestRevision1
#if targetEnvironment(simulator)
            request.usesCPUOnly = true
#endif

            let handler = VNImageRequestHandler(
                cvPixelBuffer: pixelBuffer,
                orientation: orientation,
                options: [:]
            )
            guard (try? handler.perform([request])) != nil else { continue }

            let candidates = (request.results ?? []).map { observation in
                PersonRelocationCandidate(
                    boundingBox: observation.boundingBox,
                    confidence: observation.confidence
                )
            }

            if let best = PersonRelocationMatcher.bestMatch(
                previous: lastBoundingBox,
                candidates: candidates
            ) {
                return (best.boundingBox, best.confidence)
            }
        }
        return nil
    }

    private static func relocatePerson(
        in image: CGImage,
        near lastBoundingBox: CGRect
    ) -> (boundingBox: CGRect, confidence: Float)? {
        let revisions = [
            VNDetectHumanRectanglesRequestRevision2,
            VNDetectHumanRectanglesRequestRevision1
        ]

        for revision in revisions {
            let request = VNDetectHumanRectanglesRequest()
            request.revision = revision
            request.upperBodyOnly =
                revision == VNDetectHumanRectanglesRequestRevision1
#if targetEnvironment(simulator)
            request.usesCPUOnly = true
#endif
            let handler = VNImageRequestHandler(
                cgImage: image,
                orientation: .up,
                options: [:]
            )
            guard (try? handler.perform([request])) != nil else { continue }

            let candidates = (request.results ?? []).map { observation in
                PersonRelocationCandidate(
                    boundingBox: observation.boundingBox,
                    confidence: observation.confidence
                )
            }
            if let best = PersonRelocationMatcher.bestMatch(
                previous: lastBoundingBox,
                candidates: candidates
            ) {
                return (best.boundingBox, best.confidence)
            }
        }
        return nil
    }

    private static func isUsable(
        boundingBox: CGRect,
        confidence: Float
    ) -> Bool {
        guard confidence >= 0.3,
              boundingBox.width >= 0.025,
              boundingBox.height >= 0.06 else {
            return false
        }

        let visible = boundingBox.intersection(
            CGRect(x: 0, y: 0, width: 1, height: 1)
        )
        guard !visible.isNull, !visible.isEmpty else { return false }
        let fullArea = boundingBox.width * boundingBox.height
        let visibleArea = visible.width * visible.height
        return fullArea > 0 && visibleArea / fullArea >= 0.9
    }

    private static func validFrameRuns(
        _ frames: [OfflineTrackedFrame],
        frameDuration: CMTime
    ) -> [[OfflineTrackedFrame]] {
        var runs: [[OfflineTrackedFrame]] = []
        var current: [OfflineTrackedFrame] = []
        let maximumContinuousGap = frameDuration.seconds * 1.5

        for frame in frames {
            if frame.isValid {
                if let previous = current.last,
                   frame.sourceTime.seconds - previous.sourceTime.seconds >
                    maximumContinuousGap {
                    runs.append(current)
                    current = []
                }
                current.append(frame)
            } else if !current.isEmpty {
                runs.append(current)
                current = []
            }
        }
        if !current.isEmpty {
            runs.append(current)
        }
        return runs
    }

    private static func normalizedFrames(
        _ frames: [OfflineTrackedFrame],
        fps: Float
    ) -> [OfflineTrackedFrame] {
        let duplicateTolerance = 0.5 / Double(max(fps, 1))
        let sorted = frames.sorted {
            CMTimeCompare($0.sourceTime, $1.sourceTime) < 0
        }
        var normalized: [OfflineTrackedFrame] = []
        normalized.reserveCapacity(sorted.count)

        for frame in sorted {
            if let last = normalized.last,
               abs(frame.sourceTime.seconds - last.sourceTime.seconds) <
                duplicateTolerance {
                // Prefer the later-produced frame. At the selection boundary
                // this is the AVAssetReader frame, which has the exact PTS.
                normalized[normalized.count - 1] = frame
            } else {
                normalized.append(frame)
            }
        }
        return normalized
    }

    private static func stablePersonAspect(
        frames: [OutputTrackedFrame],
        sourceAspect: CGFloat,
        requestedAspect: CGFloat
    ) -> CGFloat {
        max(0.45, min(requestedAspect, 16.0 / 9.0))
    }

    private static func outputSize(
        sourceSize: CGSize,
        aspect: CGFloat
    ) -> CGSize {
        var height = min(sourceSize.height, 1280)
        var width = height * aspect
        if width > sourceSize.width {
            width = sourceSize.width
            height = width / aspect
        }

        let evenWidth = max(2, floor(width / 2) * 2)
        let evenHeight = max(2, floor(height / 2) * 2)
        return CGSize(width: evenWidth, height: evenHeight)
    }

    private static func makeInstructions(
        frames: [OutputTrackedFrame],
        compositionTrack: AVCompositionTrack,
        outputDuration: CMTime,
        frameDuration: CMTime,
        orientedSize: CGSize,
        outputSize: CGSize,
        normalizedPreferredTransform: CGAffineTransform,
        targetAspect: CGFloat,
        safetyScale: CGFloat,
        cameraMotion: CameraMotionOption
    ) -> [AVVideoCompositionInstructionProtocol] {
        let cropRects = stabilizedCropRects(
            frames: frames,
            orientedSize: orientedSize,
            targetAspect: targetAspect,
            safetyScale: safetyScale,
            cameraMotion: cameraMotion
        )

        return frames.enumerated().map { index, frame in
            let nextTime = index + 1 < frames.count
                ? frames[index + 1].outputTime
                : outputDuration
            let exactDuration = CMTimeSubtract(nextTime, frame.outputTime)
            let duration = exactDuration > .zero
                ? exactDuration
                : frameDuration
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(
                start: frame.outputTime,
                duration: duration
            )

            let layer = AVMutableVideoCompositionLayerInstruction(
                assetTrack: compositionTrack
            )
            let crop = cropRects[index]
            let pixelCrop = CGRect(
                x: crop.minX * orientedSize.width,
                y: (1 - crop.maxY) * orientedSize.height,
                width: crop.width * orientedSize.width,
                height: crop.height * orientedSize.height
            )
            let scale = min(
                outputSize.width / pixelCrop.width,
                outputSize.height / pixelCrop.height
            )
            // Construct the post-orientation matrix explicitly. Translation
            // must be expressed in output pixels, so it includes `scale`.
            // Using translatedBy/scaledBy here is easy to get wrong because
            // their concatenation order changes whether tx/ty are scaled.
            let cropTransform = CGAffineTransform(
                a: scale,
                b: 0,
                c: 0,
                d: scale,
                tx: -pixelCrop.minX * scale,
                ty: -pixelCrop.minY * scale
            )
            layer.setTransform(
                normalizedPreferredTransform.concatenating(cropTransform),
                at: frame.outputTime
            )
            instruction.layerInstructions = [layer]
            return instruction
        }
    }

    private static func stabilizedCropRects(
        frames: [OutputTrackedFrame],
        orientedSize: CGSize,
        targetAspect: CGFloat,
        safetyScale: CGFloat,
        cameraMotion: CameraMotionOption
    ) -> [CGRect] {
        ClipCropMath.stabilizedCropRects(
            boundingBoxes: frames.map(\.boundingBox),
            orientedSize: orientedSize,
            targetAspect: targetAspect,
            safetyScale: safetyScale,
            cameraMotion: cameraMotion
        )
    }

    private static func normalizedTransform(
        _ preferredTransform: CGAffineTransform,
        naturalSize: CGSize
    ) -> CGAffineTransform {
        let transformedRect = CGRect(
            origin: .zero,
            size: naturalSize
        ).applying(preferredTransform)
        return preferredTransform.concatenating(
            CGAffineTransform(
                translationX: -transformedRect.minX,
                y: -transformedRect.minY
            )
        )
    }

    private static func smooth(
        previous: CGRect,
        current: CGRect,
        alpha: CGFloat
    ) -> CGRect {
        CGRect(
            x: previous.minX + (current.minX - previous.minX) * alpha,
            y: previous.minY + (current.minY - previous.minY) * alpha,
            width: previous.width + (current.width - previous.width) * alpha,
            height: previous.height + (current.height - previous.height) * alpha
        )
    }

    private static func visionOrientation(
        for transform: CGAffineTransform
    ) -> CGImagePropertyOrientation {
        let epsilon: CGFloat = 0.01
        if abs(transform.a) < epsilon,
           transform.b > 0,
           transform.c < 0,
           abs(transform.d) < epsilon {
            return .right
        }
        if abs(transform.a) < epsilon,
           transform.b < 0,
           transform.c > 0,
           abs(transform.d) < epsilon {
            return .left
        }
        if transform.a < 0, transform.d < 0 {
            return .down
        }
        return .up
    }
}

private enum SinglePersonClipError: LocalizedError {
    case noVideoTrack
    case readerFailed
    case noValidFrames
    case compositionFailed
    case exportFailed

    var errorDescription: String? {
        switch self {
        case .noVideoTrack:
            return "视频中没有可处理的画面轨道"
        case .readerFailed:
            return "无法逐帧读取视频"
        case .noValidFrames:
            return "目标人物没有足够的清晰有效画面"
        case .compositionFailed:
            return "无法创建单人视频时间线"
        case .exportFailed:
            return "单人 MP4 导出失败"
        }
    }
}
