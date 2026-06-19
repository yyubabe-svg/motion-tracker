import AVFoundation
import CoreImage
import Foundation

final class VideoNormalizationService {
    func normalize(ref: AVAsset, prac: AVAsset) async throws -> (ref: AVAsset, prac: AVAsset) {
        async let refNorm = normalizeSingle(ref)
        async let pracNorm = normalizeSingle(prac)
        return try await (refNorm, pracNorm)
    }

    private func normalizeSingle(_ asset: AVAsset) async throws -> AVAsset {
        let targetFPS: Float = 30
        let targetHeight: CGFloat = 720

        try Task.checkCancellation()
        guard let sourceVideoTrack = try await asset.load(.tracks)
            .first(where: { $0.mediaType == .video }) else {
            throw ProcessingError.noVideoTrack
        }
        let naturalSize = try await sourceVideoTrack.load(.naturalSize)
        let preferredTransform = try await sourceVideoTrack.load(.preferredTransform)
        let duration = try await asset.load(.duration)
        let orientedSize = applyTransform(to: naturalSize, with: preferredTransform)
        guard orientedSize.width > 0, orientedSize.height > 0 else {
            throw ProcessingError.compositionFailed
        }
        let scale = targetHeight / orientedSize.height
        let scaledWidth = Int((orientedSize.width * scale).rounded())
        let evenWidth = max(2, scaledWidth - scaledWidth % 2)
        let renderSize = CGSize(width: evenWidth, height: Int(targetHeight))

        let composition = AVMutableComposition()
        guard let compVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw ProcessingError.compositionFailed }

        let timeRange = CMTimeRange(start: .zero, duration: duration)
        try compVideoTrack.insertTimeRange(timeRange, of: sourceVideoTrack, at: .zero)
        if let sourceAudioTrack = try await asset.load(.tracks)
            .first(where: { $0.mediaType == .audio }),
           let compAudioTrack = composition.addMutableTrack(
               withMediaType: .audio,
               preferredTrackID: kCMPersistentTrackID_Invalid
           ) {
            let audioRange = try await sourceAudioTrack.load(.timeRange)
            let availableRange = CMTimeRangeGetIntersection(
                timeRange,
                otherRange: audioRange
            )
            if !availableRange.isEmpty {
                try compAudioTrack.insertTimeRange(
                    availableRange,
                    of: sourceAudioTrack,
                    at: availableRange.start
                )
            }
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: Int32(targetFPS))
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = timeRange
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compVideoTrack)
        layerInstruction.setTransform(preferredTransform.scaledBy(x: scale, y: scale), at: .zero)
        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]

        let outputURL = TemporaryFileStore.makeURL(prefix: "normalized", fileExtension: "mp4")
        guard let exportSession = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else { throw ProcessingError.exportFailed }
        exportSession.outputURL = outputURL
        exportSession.outputFileType = .mp4
        exportSession.videoComposition = videoComposition
        try await exportSession.exportCancellable()
        try Task.checkCancellation()
        return AVAsset(url: outputURL)
    }
}

final class PoseFrameExtractionService {
    private let poseService: PoseDetectionService
    private let poseDetector: (CIImage) throws -> PoseResult?
    private let analysisFPS: Float = 10

    init(
        poseDetector: ((CIImage) throws -> PoseResult?)? = nil
    ) {
        let poseService = PoseDetectionService()
        self.poseService = poseService
        self.poseDetector = poseDetector ?? poseService.detectPoseThrowing(from:)
    }

    func detectsPersistentMultiplePeople(in asset: AVAsset) async throws -> Bool {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let duration = try await asset.load(.duration).seconds
        let fractions: [Double] = [0.1, 0.3, 0.5, 0.7, 0.9]
        var multiPersonSamples = 0

        for fraction in fractions {
            try Task.checkCancellation()
            let time = CMTime(
                seconds: max(0, duration * fraction),
                preferredTimescale: 600
            )
            guard let image = try? generator.copyCGImage(at: time, actualTime: nil) else { continue }
            let count = poseService.detectAllPersons(from: CIImage(cgImage: image)).count
            if count > 1 { multiPersonSamples += 1 }
        }

        return multiPersonSamples >= 2
    }

    func extractPoseFrames(
        from asset: AVAsset,
        label: String = "视频",
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> DanceSequence {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let sourceFPS = try await detectFPS(asset)
        let fps = min(sourceFPS, analysisFPS)
        let duration = try await asset.load(.duration).seconds
        let totalFrames = max(1, Int(duration * Double(fps)))
        var poseResults: [PoseResult] = []
        var consecutiveVisionFailures = 0

        for frameIdx in 0..<totalFrames {
            try Task.checkCancellation()
            if frameIdx % 20 == 0 { await Task.yield() }
            var visionError: Error?
            autoreleasepool {
                let timestamp = Double(frameIdx) / Double(fps)
                let time = CMTime(seconds: timestamp, preferredTimescale: 600)
                guard let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) else {
                    poseResults.append(PoseResult(
                        keypoints: [], timestamp: timestamp, confidence: 0,
                        imageWidth: 0, imageHeight: 0
                    ))
                    return
                }
                do {
                    if var result = try poseDetector(CIImage(cgImage: cgImage)) {
                        result.timestamp = timestamp
                        poseResults.append(result)
                    } else {
                        poseResults.append(PoseResult(
                            keypoints: [], timestamp: timestamp, confidence: 0,
                            imageWidth: cgImage.width, imageHeight: cgImage.height
                        ))
                    }
                } catch {
                    poseResults.append(PoseResult(
                        keypoints: [], timestamp: timestamp, confidence: 0,
                        imageWidth: cgImage.width, imageHeight: cgImage.height
                    ))
                    visionError = error
                }
            }

            if let visionError {
                consecutiveVisionFailures += 1
                if consecutiveVisionFailures >= 3 {
                    throw ProcessingError.poseDetectionFailed(
                        label,
                        visionError.localizedDescription
                    )
                }
            } else {
                consecutiveVisionFailures = 0
            }
            progress?(Double(frameIdx + 1) / Double(totalFrames))
        }
        return DanceSequence(frames: poseResults, fps: fps, duration: duration)
    }

    private func detectFPS(_ asset: AVAsset) async throws -> Float {
        let tracks = try await asset.load(.tracks)
        guard let videoTrack = tracks.first(where: { $0.mediaType == .video }) else { return 30 }
        let fps = try await videoTrack.load(.nominalFrameRate)
        return fps > 0 ? fps : 30
    }
}

final class ComparisonVideoComposer {
    static func alignmentSampleDuration(_ path: [AlignmentPair]) -> TimeInterval {
        func positiveDeltas(_ times: [TimeInterval]) -> [TimeInterval] {
            zip(times.dropFirst(), times)
                .map { $0.0 - $0.1 }
                .filter { $0 > 0.001 }
        }
        let deltas = (
            positiveDeltas(path.compactMap(\.refTime))
            + positiveDeltas(path.compactMap(\.pracTime))
        ).sorted()
        let median = deltas.isEmpty ? 0.1 : deltas[deltas.count / 2]
        return min(0.2, max(1.0 / 60.0, median))
    }

    func createSideBySideVideo(
        ref: AVAsset,
        prac: AVAsset,
        alignmentPath: [AlignmentPair]
    ) async throws -> AVAsset {
        guard let refVideoTrack = try await ref.load(.tracks)
            .first(where: { $0.mediaType == .video }),
              let pracVideoTrack = try await prac.load(.tracks)
            .first(where: { $0.mediaType == .video }) else {
            throw ProcessingError.noVideoTrack
        }

        let refSize = try await refVideoTrack.load(.naturalSize)
        let refTransform = try await refVideoTrack.load(.preferredTransform)
        let pracTransform = try await pracVideoTrack.load(.preferredTransform)
        let refDuration = try await ref.load(.duration)
        let pracDuration = try await prac.load(.duration)
        let orientedRefSize = applyTransform(to: refSize, with: refTransform)
        let composition = AVMutableComposition()
        guard let compRefTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ), let compPracTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw ProcessingError.compositionFailed
        }

        let sampleDuration = CMTime(
            seconds: Self.alignmentSampleDuration(alignmentPath),
            preferredTimescale: 600
        )
        let renderFrameDuration = CMTime(value: 1, timescale: 30)
        var currentTime = CMTime.zero
        for pair in alignmentPath {
            try Task.checkCancellation()
            let refSeconds = pair.refTime ?? Double(pair.ref) / 30
            let pracSeconds = pair.pracTime ?? Double(pair.prac) / 30
            let refTime = CMTime(seconds: refSeconds, preferredTimescale: 600)
            let pracTime = CMTime(seconds: pracSeconds, preferredTimescale: 600)
            guard refTime >= .zero, pracTime >= .zero,
                  CMTimeAdd(refTime, sampleDuration) <= refDuration,
                  CMTimeAdd(pracTime, sampleDuration) <= pracDuration else { continue }
            try compRefTrack.insertTimeRange(
                CMTimeRange(start: refTime, duration: sampleDuration),
                of: refVideoTrack,
                at: currentTime
            )
            try compPracTrack.insertTimeRange(
                CMTimeRange(start: pracTime, duration: sampleDuration),
                of: pracVideoTrack,
                at: currentTime
            )
            currentTime = CMTimeAdd(currentTime, sampleDuration)
        }

        guard currentTime > .zero else { throw ProcessingError.compositionFailed }

        let videoComposition = AVMutableVideoComposition()
        let panelSize = CGSize(width: 720, height: 720)
        videoComposition.renderSize = CGSize(width: panelSize.width * 2, height: panelSize.height)
        videoComposition.frameDuration = renderFrameDuration
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: currentTime)

        let refLayer = AVMutableVideoCompositionLayerInstruction(assetTrack: compRefTrack)
        refLayer.setTransform(
            aspectFitTransform(
                preferredTransform: refTransform,
                orientedSize: orientedRefSize,
                panelSize: panelSize,
                panelOriginX: 0
            ),
            at: .zero
        )
        let pracLayer = AVMutableVideoCompositionLayerInstruction(assetTrack: compPracTrack)
        let pracSize = try await pracVideoTrack.load(.naturalSize)
        let orientedPracSize = applyTransform(to: pracSize, with: pracTransform)
        pracLayer.setTransform(
            aspectFitTransform(
                preferredTransform: pracTransform,
                orientedSize: orientedPracSize,
                panelSize: panelSize,
                panelOriginX: panelSize.width
            ),
            at: .zero
        )
        instruction.layerInstructions = [refLayer, pracLayer]
        videoComposition.instructions = [instruction]

        let outputURL = TemporaryFileStore.makeURL(prefix: "comparison", fileExtension: "mp4")
        guard let exportSession = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else { throw ProcessingError.exportFailed }
        exportSession.outputURL = outputURL
        exportSession.outputFileType = .mp4
        exportSession.videoComposition = videoComposition
        try await exportSession.exportCancellable()
        try Task.checkCancellation()
        return AVAsset(url: outputURL)
    }

    private func aspectFitTransform(
        preferredTransform: CGAffineTransform,
        orientedSize: CGSize,
        panelSize: CGSize,
        panelOriginX: CGFloat
    ) -> CGAffineTransform {
        let scale = min(
            panelSize.width / orientedSize.width,
            panelSize.height / orientedSize.height
        )
        let x = panelOriginX + (panelSize.width - orientedSize.width * scale) / 2
        let y = (panelSize.height - orientedSize.height * scale) / 2
        return preferredTransform
            .scaledBy(x: scale, y: scale)
            .concatenating(CGAffineTransform(translationX: x, y: y))
    }
}
