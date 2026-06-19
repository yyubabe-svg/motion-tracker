import Foundation
import AVFoundation
import Vision
import CoreImage
import Accelerate
import CoreGraphics
import Photos

/// Video processing: crop single person, normalize, extract frames.
/// Covers Step 2 (person detection), Step 3 (cropping), Step 4 (normalization).
final class VideoProcessingService {
    private let poseService = PoseDetectionService()

    // MARK: - Step 2: Detect all persons in video

    func detectPersons(in asset: AVAsset) async throws -> (persons: [DetectedPerson], firstFrame: CGImage?) {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceAfter = .zero
        generator.requestedTimeToleranceBefore = .zero

        var firstFrame: CGImage?
        do {
            firstFrame = try generator.copyCGImage(
                at: CMTime(seconds: 0, preferredTimescale: 600), actualTime: nil)
        } catch {
            print("VideoProcessingService: unable to get first frame - \(error.localizedDescription)")
        }

        let duration = try await asset.load(.duration).seconds

        // Dense sampling: every 0.15s for better coverage of moving persons
        let sampleInterval: Double = 0.15
        let sampleCount = max(8, Int(duration / sampleInterval))
        var times: [NSValue] = []
        for i in 0..<sampleCount {
            let time = Double(i) * sampleInterval
            times.append(NSValue(time: CMTime(seconds: min(time, duration - 0.1), preferredTimescale: 600)))
        }

        var personTracks: [Int: [(bbox: CGRect, frameIdx: Int)]] = [:]
        var nextId = 0
        var firstFrameBBoxes: [Int: CGRect] = [:]
        var totalDetections = 0

        for (frameIdx, timeValue) in times.enumerated() {
            autoreleasepool {
                do {
                    let cgImage = try generator.copyCGImage(at: timeValue.timeValue, actualTime: nil)
                    let ciImage = CIImage(cgImage: cgImage)
                    let observations = poseService.detectAllPersons(from: ciImage)
                    totalDetections += observations.count

                    var unassignedBoxes: [CGRect] = []
                    for (obs, _) in observations {
                        guard let bbox = PoseDetectionService.boundingBox(for: obs) else { continue }
                        if bbox.isNaN || bbox.isEmpty || bbox.width < 0.04 || bbox.height < 0.08 { continue }
                        unassignedBoxes.append(bbox)
                    }

                    // Match to existing tracks by IoU
                    for (trackId, track) in personTracks {
                        guard let lastTrack = track.last else { continue }
                        if let best = bestMatchingBox(
                            previous: lastTrack.bbox,
                            candidates: unassignedBoxes,
                            minimumIoU: 0.2
                        ) {
                            personTracks[trackId]!.append((best, frameIdx))
                            if let idx = unassignedBoxes.firstIndex(of: best) {
                                unassignedBoxes.remove(at: idx)
                            }
                        }
                    }

                    for bbox in unassignedBoxes {
                        personTracks[nextId] = [(bbox, frameIdx)]
                        if firstFrameBBoxes[nextId] == nil {
                            firstFrameBBoxes[nextId] = bbox
                        }
                        nextId += 1
                    }
                } catch {
                    // skip frames that fail to decode
                }
            }
        }

        print("detectPersons: \(sampleCount) frames, \(totalDetections) raw detections, \(personTracks.count) tracks")

        // Keep tracks appearing in ≥ 2 frames
        let minFramesThreshold = 2
        let filteredTracks = personTracks.filter { $0.value.count >= minFramesThreshold }

        var persons: [DetectedPerson] = []
        for (id, track) in filteredTracks {
            guard !track.isEmpty else { continue }
            var avgBox = CGRect.zero
            let n = CGFloat(track.count)
            for elem in track {
                avgBox.origin.x += elem.bbox.origin.x / n
                avgBox.origin.y += elem.bbox.origin.y / n
                avgBox.size.width += elem.bbox.width / n
                avgBox.size.height += elem.bbox.height / n
            }
            let confidence = Float(track.count) / Float(sampleCount)
            persons.append(DetectedPerson(
                id: id, boundingBox: avgBox,
                confidence: confidence, averageBBox: avgBox))
        }

        if persons.isEmpty && !personTracks.isEmpty {
            var fallback: [DetectedPerson] = []
            for (id, track) in personTracks {
                guard let first = track.first else { continue }
                fallback.append(DetectedPerson(
                    id: id, boundingBox: first.bbox,
                    confidence: 0.3, averageBBox: first.bbox))
            }
            print("detectPersons: fallback to \(fallback.count) unfiltered track(s)")
            persons = fallback.sorted { $0.confidence > $1.confidence }
        } else {
            print("detectPersons: final \(persons.count) person(s)")
        }

        return (persons.sorted { $0.confidence > $1.confidence }, firstFrame)
    }

    // MARK: - Step 3: Crop selected person from video (per-frame tracked)

    /// Tracks the person per-frame, then uses `AVVideoComposition(asset:applyingCIFiltersWithHandler:)`
    /// to zoom/pan each frame so the person stays centered. Output keeps the source video's natural
    /// resolution — no `renderSize` / `frameDuration` assignment needed, avoiding the read-only
    /// property errors of the previous approach.
    func cropPerson(from asset: AVAsset, personId: Int, manualBox: CGRect? = nil) async throws -> AVAsset {
        let tracks = try await trackPersonPerFrame(in: asset, personId: personId, manualBox: manualBox)
        guard !tracks.isEmpty else { throw ProcessingError.personNotFound }

        guard let assetVideoTrack = try await asset.load(.tracks).first(where: { $0.mediaType == .video }) else {
            throw ProcessingError.noVideoTrack
        }
        let naturalSize = try await assetVideoTrack.load(.naturalSize)
        let preferredTransform = try await assetVideoTrack.load(.preferredTransform)
        let duration = try await asset.load(.duration)
        let fps = try await detectFPS(asset)

        let orientedSize = applyTransform(to: naturalSize, with: preferredTransform)
        // Output matches oriented input size — no resize
        let outputSize = orientedSize

        // --- Pre-compute a stable zoom level across all tracked frames ---
        // Use the 90th-percentile bbox size so one outlier doesn't force extreme zoom-out.
        let sortedAreas = tracks.map { $0.bbox.width * $0.bbox.height }.sorted()
        let typicalIdx = min(Int(Double(sortedAreas.count) * 0.9), sortedAreas.count - 1)
        let typicalBboxArea = sortedAreas.isEmpty ? 0.1 : max(sortedAreas[typicalIdx], 0.02)
        let typicalBboxDim = sqrt(typicalBboxArea) // geometric-mean side length
        // Zoom so the person fills ~60% of the frame height
        let targetFill: CGFloat = 0.6
        let baseScale = (outputSize.height * targetFill) / (typicalBboxDim * outputSize.height)
        // Clamp zoom to [0.8x, 3.0x] to avoid extreme zoom-in / zoom-out
        let zoom = min(3.0, max(0.8, baseScale))

        // Build composition with original video + audio
        let composition = AVMutableComposition()
        guard let compVideoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw ProcessingError.compositionFailed }
        let timeRange = CMTimeRange(start: .zero, duration: duration)
        try compVideoTrack.insertTimeRange(timeRange, of: assetVideoTrack, at: .zero)

        if let assetAudioTrack = try await asset.load(.tracks).first(where: { $0.mediaType == .audio }),
           let compAudioTrack = composition.addMutableTrack(
               withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try compAudioTrack.insertTimeRange(timeRange, of: assetAudioTrack, at: .zero)
        }

        // Per-frame crop via CIFilter handler (no renderSize assignment needed)
        let videoComposition = AVVideoComposition(
            asset: composition,
            applyingCIFiltersWithHandler: { [tracks, preferredTransform, zoom, outputSize] request in
                let time = CMTimeGetSeconds(request.compositionTime)
                let frameIdx = Int(round(time * Double(fps)))
                let idx = min(max(frameIdx, 0), tracks.count - 1)
                let bbox = tracks[idx].bbox

                var image = request.sourceImage
                image = image.transformed(by: preferredTransform)
                let extent = image.extent
                guard extent.width > 0, extent.height > 0 else {
                    request.finish(with: request.sourceImage, context: nil)
                    return
                }

                // Vision bbox (top-left origin) → CIImage coords (bottom-left origin)
                let pixelBbox = CGRect(
                    x: bbox.origin.x * extent.width,
                    y: (1 - bbox.origin.y - bbox.size.height) * extent.height,
                    width: bbox.size.width * extent.width,
                    height: bbox.size.height * extent.height)

                let padding: CGFloat = 0.2
                let padW = pixelBbox.width * padding
                let padH = pixelBbox.height * padding
                let padded = CGRect(
                    x: max(0, pixelBbox.origin.x - padW),
                    y: max(0, pixelBbox.origin.y - padH),
                    width: min(extent.width - max(0, pixelBbox.origin.x - padW),
                               pixelBbox.width + 2 * padW),
                    height: min(extent.height - max(0, pixelBbox.origin.y - padH),
                                pixelBbox.height + 2 * padH))

                let scale = min(outputSize.width / padded.width, outputSize.height / padded.height)
                // Blend per-frame zoom with stable base zoom for smoothness
                let blendedScale = scale * 0.4 + zoom * 0.6
                let tx = outputSize.width / 2 - padded.midX * blendedScale
                let ty = outputSize.height / 2 - padded.midY * blendedScale
                let transform = CGAffineTransform(scaleX: blendedScale, y: blendedScale)
                    .translatedBy(x: tx, y: ty)

                let output = image.transformed(by: transform)
                    .cropped(to: CGRect(origin: .zero, size: outputSize))
                request.finish(with: output, context: nil)
            })

        // Export via AVAssetExportSession — simple, reliable, no reader/writer deadlocks
        let outputURL = TemporaryFileStore.makeURL(prefix: "crop", fileExtension: "mp4")
        guard let exportSession = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetHighestQuality
        ) else { throw ProcessingError.exportFailed }

        exportSession.outputURL = outputURL
        exportSession.outputFileType = .mp4
        exportSession.videoComposition = videoComposition
        try await exportSession.exportCancellable()

        print("cropPerson: done — \(outputURL)")
        return AVAsset(url: outputURL)
    }

    // MARK: - Save video to Photos Library (async/await)

    func saveVideoToLibrary(_ asset: AVAsset) async throws {
        guard let urlAsset = asset as? AVURLAsset else {
            throw ProcessingError.saveFailed
        }
        let url = urlAsset.url

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ProcessingError.saveFailed
        }

        let status = await withCheckedContinuation { (continuation: CheckedContinuation<PHAuthorizationStatus, Never>) in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { s in
                continuation.resume(returning: s)
            }
        }
        guard status == .authorized || status == .limited else {
            throw ProcessingError.saveFailed
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            } completionHandler: { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? ProcessingError.saveFailed)
                }
            }
        }
    }


    // MARK: - Per-frame Person Tracking Helper

    func trackPersonPerFrame(
        in asset: AVAsset,
        personId: Int,
        manualBox: CGRect? = nil
    ) async throws -> [PersonFrameTrack] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true

        let fps = try await detectFPS(asset)
        let duration = try await asset.load(.duration).seconds
        let totalFrames = Int(duration * Double(fps))

        var initialBBox: CGRect
        if let manual = manualBox {
            initialBBox = manual
        } else {
            let initialPersons = try await detectPersons(in: asset).persons
            guard let selectedPerson = initialPersons.first(where: { $0.id == personId }) else {
                throw ProcessingError.personNotFound
            }
            initialBBox = selectedPerson.boundingBox
        }

        var lastBBox = initialBBox
        var tracks: [PersonFrameTrack] = []
        var frameMissCount = 0
        let maxMissFrames = 10

        for frameIdx in 0..<totalFrames {
            if frameIdx % 30 == 0 { await Task.yield() }

            autoreleasepool {
                let time = CMTime(seconds: Double(frameIdx) / Double(fps), preferredTimescale: 600)
                guard let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) else {
                    tracks.append(PersonFrameTrack(
                        frameIndex: frameIdx,
                        timestamp: Double(frameIdx) / Double(fps),
                        bbox: lastBBox,
                        isOccluded: true
                    ))
                    return
                }

                let observations = poseService.detectAllPersons(from: CIImage(cgImage: cgImage))

                let candidates = observations.compactMap {
                    PoseDetectionService.boundingBox(for: $0.0)
                }
                let bestBBox = bestMatchingBox(
                    previous: lastBBox,
                    candidates: candidates,
                    minimumIoU: 0.25
                )

                if let bbox = bestBBox {
                    let smoothed = CGRect(
                        x: lastBBox.origin.x * 0.7 + bbox.origin.x * 0.3,
                        y: lastBBox.origin.y * 0.7 + bbox.origin.y * 0.3,
                        width: lastBBox.size.width * 0.7 + bbox.size.width * 0.3,
                        height: lastBBox.size.height * 0.7 + bbox.size.height * 0.3
                    )
                    lastBBox = smoothed
                    frameMissCount = 0
                    tracks.append(PersonFrameTrack(
                        frameIndex: frameIdx,
                        timestamp: Double(frameIdx) / Double(fps),
                        bbox: smoothed,
                        isOccluded: false
                    ))
                } else {
                    frameMissCount += 1
                    if frameMissCount < maxMissFrames {
                        tracks.append(PersonFrameTrack(
                            frameIndex: frameIdx,
                            timestamp: Double(frameIdx) / Double(fps),
                            bbox: lastBBox,
                            isOccluded: true
                        ))
                    } else {
                        let expanded = CGRect(
                            x: max(0, lastBBox.origin.x - 0.02),
                            y: max(0, lastBBox.origin.y - 0.02),
                            width: min(1, lastBBox.width + 0.04),
                            height: min(1, lastBBox.height + 0.04)
                        )
                        tracks.append(PersonFrameTrack(
                            frameIndex: frameIdx,
                            timestamp: Double(frameIdx) / Double(fps),
                            bbox: expanded,
                            isOccluded: true
                        ))
                    }
                }
            }
        }

        return tracks
    }

    // MARK: - Helpers

    private func detectFPS(_ asset: AVAsset) async throws -> Float {
        let tracks = try await asset.load(.tracks)
        if let videoTrack = tracks.first(where: { $0.mediaType == .video }) {
            let fps = try await videoTrack.load(.nominalFrameRate)
            return fps > 0 ? fps : 30.0
        }
        return 30.0
    }
}
