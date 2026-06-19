@preconcurrency import AVFoundation
import Combine
import CoreGraphics
@preconcurrency import CoreVideo
import Foundation
import ImageIO
import OSLog
import Vision

struct HumanTrackBox: Identifiable, Equatable {
    let id: Int
    var boundingBox: CGRect
    var confidence: Float
}

enum TrackingAreaOption: String, CaseIterable, Identifiable, Sendable {
    case original
    case vertical
    case square
    case closeUp

    var id: String { rawValue }

    var chineseTitle: String {
        switch self {
        case .original: return "原比例"
        case .vertical: return "9:16"
        case .square: return "1:1"
        case .closeUp: return "近景"
        }
    }

    var englishTitle: String {
        switch self {
        case .original: return "Original"
        case .vertical: return "Shorts"
        case .square: return "Square"
        case .closeUp: return "Close"
        }
    }

    func outputAspect(sourceAspect: CGFloat) -> CGFloat {
        switch self {
        case .original: return sourceAspect
        case .vertical, .closeUp: return 9.0 / 16.0
        case .square: return 1
        }
    }

    var safetyScale: CGFloat {
        switch self {
        case .original: return 1.35
        case .vertical: return 1.55
        case .square: return 1.45
        case .closeUp: return 1.18
        }
    }

    func cropRect(
        around personBox: CGRect,
        sourceAspect: CGFloat
    ) -> CGRect {
        let normalizedAspect =
            outputAspect(sourceAspect: sourceAspect) / max(sourceAspect, 0.001)
        var width = personBox.width * safetyScale
        var height = personBox.height * safetyScale

        if width / height > normalizedAspect {
            height = width / normalizedAspect
        } else {
            width = height * normalizedAspect
        }

        if width > 1 {
            width = 1
            height = width / normalizedAspect
        }
        if height > 1 {
            height = 1
            width = height * normalizedAspect
        }

        let x = min(max(personBox.midX - width / 2, 0), 1 - width)
        let y = min(max(personBox.midY - height / 2, 0), 1 - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

enum ClipTargetRole: String, CaseIterable, Identifiable, Sendable {
    case student
    case coach
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .student: return "练习者"
        case .coach: return "教练"
        case .custom: return "自定义"
        }
    }

    func displayName(customName: String) -> String {
        switch self {
        case .student, .coach:
            return title
        case .custom:
            let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "人物" : trimmed
        }
    }
}

enum CameraMotionOption: String, CaseIterable, Identifiable, Sendable {
    case locked
    case gentle
    case follow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .locked: return "固定"
        case .gentle: return "轻跟随"
        case .follow: return "跟随"
        }
    }

    var subtitle: String {
        switch self {
        case .locked: return "最稳"
        case .gentle: return "推荐"
        case .follow: return "灵活"
        }
    }

    var exportAlpha: CGFloat {
        switch self {
        case .locked: return 0
        case .gentle: return 0.08
        case .follow: return 0.22
        }
    }
}

private struct VisionHuman {
    let boundingBox: CGRect
    let confidence: Float
}

private struct VisionTrackingResult {
    let boundingBox: CGRect
    let confidence: Float
}

private struct SendablePixelBuffer: @unchecked Sendable {
    let value: CVPixelBuffer
}

/// Vision requests are kept on one serial queue. `VNSequenceRequestHandler`
/// and `VNTrackObjectRequest` are stateful and must not be used concurrently.
private final class VisionHumanPipeline: @unchecked Sendable {
    private let logger = Logger(
        subsystem: "com.minddock.MotionTrackerDance",
        category: "FocusCameraVision"
    )
    private var sequenceHandler = VNSequenceRequestHandler()
    private var trackingRequest: VNTrackObjectRequest?

    func detectPeople(
        in pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation
    ) -> [VisionHuman] {
        let handler = VNImageRequestHandler(
            cvPixelBuffer: pixelBuffer,
            orientation: orientation,
            options: [:]
        )
        return performHumanDetection(with: handler)
    }

    func detectPeople(in image: CGImage) -> [VisionHuman] {
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        return performHumanDetection(with: handler)
    }

    private func performHumanDetection(
        with handler: VNImageRequestHandler
    ) -> [VisionHuman] {
        let primaryRequest = makeHumanRequest(
            revision: VNDetectHumanRectanglesRequestRevision2
        )

        do {
            try handler.perform([primaryRequest])
            let primaryResults = parse(primaryRequest.results)
            if !primaryResults.isEmpty {
                return primaryResults
            }
        } catch {
            logger.warning(
                "Human rectangle revision 2 failed: \(error.localizedDescription, privacy: .public)"
            )
        }

        // Revision 1 detects upper-body rectangles and is a useful fallback
        // on runtimes that cannot execute the full-body revision reliably.
        let fallbackRequest = makeHumanRequest(
            revision: VNDetectHumanRectanglesRequestRevision1
        )
        do {
            try handler.perform([fallbackRequest])
            return parse(fallbackRequest.results)
        } catch {
            logger.error(
                "Human rectangle fallback failed: \(error.localizedDescription, privacy: .public)"
            )
            return []
        }
    }

    func beginTracking(_ boundingBox: CGRect) {
        sequenceHandler = VNSequenceRequestHandler()
        let observation = VNDetectedObjectObservation(boundingBox: boundingBox)
        let request = VNTrackObjectRequest(detectedObjectObservation: observation)
        request.trackingLevel = .accurate
        request.isLastFrame = false
#if targetEnvironment(simulator)
        request.usesCPUOnly = true
#endif
        trackingRequest = request
    }

    func track(
        in pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation
    ) -> VisionTrackingResult? {
        guard let request = trackingRequest else { return nil }

        do {
            try sequenceHandler.perform(
                [request],
                on: pixelBuffer,
                orientation: orientation
            )
            guard let observation = request.results?.first as? VNDetectedObjectObservation else {
                return nil
            }

            request.inputObservation = observation
            return VisionTrackingResult(
                boundingBox: observation.boundingBox,
                confidence: observation.confidence
            )
        } catch {
            logger.warning(
                "Object tracking failed: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    func reset() {
        trackingRequest = nil
        sequenceHandler = VNSequenceRequestHandler()
    }

    private func makeHumanRequest(
        revision: Int
    ) -> VNDetectHumanRectanglesRequest {
        let request = VNDetectHumanRectanglesRequest()
        request.revision = revision
        request.upperBodyOnly =
            revision == VNDetectHumanRectanglesRequestRevision1
#if targetEnvironment(simulator)
        // Some Simulator runtimes cannot create the default Metal/ANE
        // inference context for this request. CPU execution keeps the
        // development and UI-test path functional without changing devices.
        request.usesCPUOnly = true
#endif
        return request
    }

    private func parse(_ observations: [VNHumanObservation]?) -> [VisionHuman] {
        (observations ?? [])
            .filter {
                $0.confidence >= 0.25 &&
                $0.boundingBox.width >= 0.035 &&
                $0.boundingBox.height >= 0.08
            }
            .map {
                VisionHuman(
                    boundingBox: $0.boundingBox,
                    confidence: $0.confidence
                )
            }
    }
}

/// Owns all AVFoundation playback and Vision detection/tracking state for
/// the first-stage Focus Camera workflow.
@MainActor
final class VideoProcessor: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case selecting
        case selected
        case tracking
        case processing
        case completed
        case lost
    }

    let player = AVPlayer()

    @Published var videoAsset: AVAsset?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var people: [HumanTrackBox] = []
    @Published private(set) var selectedTrackID: Int?
    @Published private(set) var trackedBoundingBox: CGRect?
    @Published private(set) var trackingConfidence: Float = 0
    @Published private(set) var videoDisplaySize: CGSize = .zero
    @Published private(set) var durationSeconds: Double = 0
    @Published private(set) var currentSeconds: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var statusText = "请选择一个多人舞蹈视频"
    @Published var trackingArea: TrackingAreaOption = .vertical
    @Published var targetRole: ClipTargetRole = .student
    @Published var customTargetName = ""
    @Published var cameraMotion: CameraMotionOption = .gentle
    @Published var errorMessage: String?
    @Published private(set) var processingProgress: Double = 0
    @Published private(set) var processingMessage = ""
    @Published private(set) var clipResult: SinglePersonClipResult?
    @Published private(set) var clipResults: [SinglePersonClipResult] = []
    @Published private(set) var saveSuccessMessage: String?

    var canStartTracking: Bool {
        phase == .selected && selectedTrackID != nil
    }

    var targetBoundingBox: CGRect? {
        if phase == .tracking || phase == .lost {
            return trackedBoundingBox
        }
        guard let selectedTrackID else { return nil }
        return people.first(where: { $0.id == selectedTrackID })?.boundingBox
    }

    private let visionQueue = DispatchQueue(
        label: "com.dancevibe.focus-camera.vision",
        qos: .userInitiated
    )
    private let visionPipeline = VisionHumanPipeline()
    private let clipExporter = SinglePersonClipExporter()
    private let videoProcessingService = VideoProcessingService()

    private var playerItem: AVPlayerItem?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var timeObserver: Any?
    private var visionOrientation: CGImagePropertyOrientation = .up
    private var nextTrackID = 1
    private var visionWorkInFlight = false
    private var lastDetectionTime = -Double.infinity
    private var consecutiveTrackingMisses = 0
    private var generation = 0
    private var wasPlayingBeforeScrub = false
    private var selectedAtSeconds: Double = 0
    private var clipExportTask: Task<SinglePersonClipResult, Error>?

    func loadVideo(_ asset: AVAsset) async {
        prepareForNewVideo(asset)
        phase = .loading
        statusText = "正在读取视频并检测人物..."

        do {
            guard let videoTrack = try await asset.load(.tracks)
                .first(where: { $0.mediaType == .video }) else {
                throw FocusCameraError.noVideoTrack
            }

            let naturalSize = try await videoTrack.load(.naturalSize)
            let preferredTransform = try await videoTrack.load(.preferredTransform)
            let duration = try await asset.load(.duration)

            videoDisplaySize = Self.orientedSize(
                naturalSize,
                preferredTransform: preferredTransform
            )
            visionOrientation = Self.visionOrientation(for: preferredTransform)
            durationSeconds = max(0, duration.seconds.isFinite ? duration.seconds : 0)

            installPlayerItem(for: asset)
            let initialPeople = await detectPeopleUsingImageGenerator(
                asset: asset,
                seconds: 0
            )
            applyDetections(initialPeople)

            phase = .selecting
            statusText = people.isEmpty
                ? "当前画面未检测到人物，请播放或使用 Previous / Next 查找"
                : "点击黄色人物框选择追踪目标"
        } catch {
            phase = .idle
            statusText = "视频加载失败"
            errorMessage = error.localizedDescription
        }
    }

    func selectPerson(at viewPoint: CGPoint, in viewportSize: CGSize) {
        guard phase == .selecting || phase == .selected else { return }

        let displayRect = VideoCoordinateTransform.aspectFitRect(
            videoSize: videoDisplaySize,
            in: viewportSize
        )
        guard let visionPoint = VideoCoordinateTransform.viewPointToVision(
            viewPoint,
            displayRect: displayRect
        ) else {
            return
        }

        let hit = people
            .filter { $0.boundingBox.contains(visionPoint) }
            .sorted {
                let lhsArea = $0.boundingBox.width * $0.boundingBox.height
                let rhsArea = $1.boundingBox.width * $1.boundingBox.height
                return lhsArea < rhsArea
            }
            .first

        guard let hit else { return }
        selectedTrackID = hit.id
        selectedAtSeconds = currentSeconds
        trackedBoundingBox = hit.boundingBox
        trackingConfidence = hit.confidence
        phase = .selected
        pause()
        statusText = "已选择人物 \(hit.id)，可以开始追踪"
    }

    func startTracking() {
        guard canStartTracking, let boundingBox = targetBoundingBox else { return }

        visionQueue.sync {
            visionPipeline.beginTracking(boundingBox)
        }
        trackedBoundingBox = boundingBox
        consecutiveTrackingMisses = 0
        phase = .tracking
        statusText = "目标已锁定，正在持续追踪"
        play()
    }

    func createSinglePersonClip() async {
        guard canStartTracking,
              let asset = videoAsset,
              let boundingBox = targetBoundingBox else {
            return
        }

        pause()
        phase = .processing
        processingProgress = 0
        processingMessage = "正在初始化全视频追踪..."
        statusText = "正在生成单人舞蹈视频"
        clipResult = nil
        saveSuccessMessage = nil

        do {
            let sourceAspect = videoDisplaySize.width / max(videoDisplaySize.height, 1)
            let targetLabel = targetRole.displayName(customName: customTargetName)
            let exportTask = Task {
                try await clipExporter.export(
                    asset: asset,
                    initialBoundingBox: boundingBox,
                    selectedAt: selectedAtSeconds,
                    targetLabel: targetLabel,
                    outputPresetLabel: trackingArea.chineseTitle,
                    outputAspect: trackingArea.outputAspect(sourceAspect: sourceAspect),
                    safetyScale: trackingArea.safetyScale,
                    cameraMotion: cameraMotion
                ) { [weak self] update in
                    Task { @MainActor [weak self] in
                        guard let self, self.phase == .processing else { return }
                        self.processingProgress = update.fraction
                        self.processingMessage = update.message
                    }
                }
            }
            clipExportTask = exportTask
            let result = try await exportTask.value

            clipResult = result
            clipResults.insert(result, at: 0)
            processingProgress = 1
            processingMessage = "单人视频剪辑完成"
            phase = .completed
            statusText = "已生成 \(targetLabel) 单人 MP4"
        } catch is CancellationError {
            processingProgress = 0
            processingMessage = ""
            phase = .selected
            statusText = "已取消剪辑，可以重新选择目标或再次导出"
        } catch {
            processingProgress = 0
            processingMessage = ""
            phase = .selected
            statusText = "剪辑失败，可以重新开始"
            errorMessage = error.localizedDescription
        }
        clipExportTask = nil
    }

    func cancelSinglePersonClipExport() {
        guard phase == .processing else { return }
        processingMessage = "正在取消导出..."
        statusText = "正在取消剪辑"
        clipExportTask?.cancel()
    }

    func resetSelectionForCurrentVideo() {
        guard videoAsset != nil else {
            reset()
            return
        }

        generation += 1
        pause()
        selectedTrackID = nil
        trackedBoundingBox = nil
        trackingConfidence = 0
        phase = .selecting
        statusText = "请选择同一视频中的剪辑目标"
        processingProgress = 0
        processingMessage = ""
        clipResult = nil
        saveSuccessMessage = nil
        consecutiveTrackingMisses = 0
        selectedAtSeconds = 0
        visionWorkInFlight = false
        visionQueue.sync { visionPipeline.reset() }
        Task { await scanFrame(at: currentSeconds) }
    }

    func saveClipToPhotoLibrary(_ result: SinglePersonClipResult? = nil) async {
        guard let result = result ?? clipResult else { return }
        saveSuccessMessage = nil
        do {
            try await videoProcessingService.saveVideoToLibrary(result.asset)
            saveSuccessMessage = "\(result.targetLabel) 已保存到相册"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

#if DEBUG
    func seedClipResultForTesting(_ result: SinglePersonClipResult) {
        videoAsset = result.asset
        clipResult = result
        clipResults = [result]
    }
#endif

    func togglePlayback() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard player.currentItem != nil else { return }
        if currentSeconds >= durationSeconds - 0.05 {
            player.seek(to: .zero)
        }
        player.play()
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func beginScrubbing() {
        wasPlayingBeforeScrub = isPlaying
        pause()
    }

    func updateScrubPosition(_ seconds: Double) {
        let clamped = min(max(seconds, 0), max(durationSeconds, 0))
        currentSeconds = clamped
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    func endScrubbing() {
        guard phase == .selecting || phase == .selected else { return }
        Task {
            await scanFrame(at: currentSeconds)
            if wasPlayingBeforeScrub {
                play()
            }
        }
    }

    func step(direction: Int) {
        guard phase == .selecting || phase == .selected,
              videoAsset != nil else {
            return
        }
        pause()
        let target = min(
            max(currentSeconds + Double(direction) * 0.5, 0),
            durationSeconds
        )
        updateScrubPosition(target)
        Task { await scanFrame(at: target) }
    }

    func reset() {
        clipExportTask?.cancel()
        clipExportTask = nil
        generation += 1
        removeTimeObserver()
        player.pause()
        player.replaceCurrentItem(with: nil)
        playerItem = nil
        videoOutput = nil
        videoAsset = nil
        phase = .idle
        people = []
        selectedTrackID = nil
        trackedBoundingBox = nil
        trackingConfidence = 0
        videoDisplaySize = .zero
        durationSeconds = 0
        currentSeconds = 0
        isPlaying = false
        statusText = "请选择一个多人舞蹈视频"
        trackingArea = .vertical
        targetRole = .student
        customTargetName = ""
        cameraMotion = .gentle
        errorMessage = nil
        processingProgress = 0
        processingMessage = ""
        clipResult = nil
        clipResults = []
        saveSuccessMessage = nil
        nextTrackID = 1
        visionWorkInFlight = false
        lastDetectionTime = -Double.infinity
        consecutiveTrackingMisses = 0
        selectedAtSeconds = 0
        visionQueue.sync { visionPipeline.reset() }
    }

    // MARK: - Playback

    private func prepareForNewVideo(_ asset: AVAsset) {
        clipExportTask?.cancel()
        clipExportTask = nil
        generation += 1
        removeTimeObserver()
        player.pause()
        player.replaceCurrentItem(with: nil)
        visionQueue.sync { visionPipeline.reset() }

        videoAsset = asset
        people = []
        selectedTrackID = nil
        trackedBoundingBox = nil
        trackingConfidence = 0
        processingProgress = 0
        processingMessage = ""
        clipResult = nil
        clipResults = []
        saveSuccessMessage = nil
        currentSeconds = 0
        durationSeconds = 0
        isPlaying = false
        nextTrackID = 1
        visionWorkInFlight = false
        lastDetectionTime = -Double.infinity
        consecutiveTrackingMisses = 0
        selectedAtSeconds = 0
    }

    private func installPlayerItem(for asset: AVAsset) {
        let item = AVPlayerItem(asset: asset)
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String:
                kCVPixelFormatType_32BGRA
        ]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attributes)
        item.add(output)

        playerItem = item
        videoOutput = output
        player.replaceCurrentItem(with: item)

        let interval = CMTime(seconds: 1.0 / 15.0, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: interval,
            queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                self?.handlePlaybackTick(time)
            }
        }
    }

    private func handlePlaybackTick(_ time: CMTime) {
        let seconds = time.seconds
        guard seconds.isFinite else { return }
        currentSeconds = seconds

        if durationSeconds > 0, seconds >= durationSeconds - 0.03 {
            isPlaying = false
        }

        guard let output = videoOutput,
              output.hasNewPixelBuffer(forItemTime: time),
              let pixelBuffer = output.copyPixelBuffer(
                forItemTime: time,
                itemTimeForDisplay: nil
              ) else {
            return
        }

        switch phase {
        case .selecting, .selected:
            guard seconds - lastDetectionTime >= 0.16 else { return }
            lastDetectionTime = seconds
            detectPeople(in: pixelBuffer)
        case .tracking:
            trackSelectedPerson(in: pixelBuffer)
        default:
            break
        }
    }

    private func removeTimeObserver() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
    }

    // MARK: - Vision

    private func detectPeople(in pixelBuffer: CVPixelBuffer) {
        guard !visionWorkInFlight else { return }
        visionWorkInFlight = true

        let pipeline = visionPipeline
        let orientation = visionOrientation
        let currentGeneration = generation
        let buffer = SendablePixelBuffer(value: pixelBuffer)

        visionQueue.async { [weak self] in
            let detections = pipeline.detectPeople(
                in: buffer.value,
                orientation: orientation
            )
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.visionWorkInFlight = false
                self.applyDetections(detections)
            }
        }
    }

    private func trackSelectedPerson(in pixelBuffer: CVPixelBuffer) {
        guard !visionWorkInFlight else { return }
        visionWorkInFlight = true

        let pipeline = visionPipeline
        let orientation = visionOrientation
        let currentGeneration = generation
        let buffer = SendablePixelBuffer(value: pixelBuffer)

        visionQueue.async { [weak self] in
            let result = pipeline.track(
                in: buffer.value,
                orientation: orientation
            )
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.visionWorkInFlight = false
                self.applyTrackingResult(result)
            }
        }
    }

    private func scanFrame(at seconds: Double) async {
        guard let asset = videoAsset else { return }
        phase = phase == .selected ? .selected : .selecting
        statusText = "正在查找当前画面中的人物..."

        let detections = await detectPeopleUsingImageGenerator(
            asset: asset,
            seconds: seconds
        )
        applyDetections(detections)
        statusText = people.isEmpty
            ? "当前画面未检测到人物，请继续查找"
            : "点击黄色人物框选择追踪目标"
    }

    private func detectPeopleUsingImageGenerator(
        asset: AVAsset,
        seconds: Double
    ) async -> [VisionHuman] {
        let pipeline = visionPipeline
        let queue = visionQueue

        return await withCheckedContinuation { continuation in
            queue.async {
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                let time = CMTime(
                    seconds: max(0, seconds),
                    preferredTimescale: 600
                )

                guard let image = try? generator.copyCGImage(
                    at: time,
                    actualTime: nil
                ) else {
                    continuation.resume(returning: [])
                    return
                }
                continuation.resume(returning: pipeline.detectPeople(in: image))
            }
        }
    }

    private func applyDetections(_ detections: [VisionHuman]) {
        guard phase != .tracking, phase != .lost else { return }

        var unmatchedExisting = people
        var updated: [HumanTrackBox] = []

        for detection in detections.sorted(by: {
            $0.boundingBox.minX < $1.boundingBox.minX
        }) {
            let bestMatch = unmatchedExisting.enumerated()
                .map { index, existing in
                    (index, existing, Self.intersectionOverUnion(
                        existing.boundingBox,
                        detection.boundingBox
                    ))
                }
                .filter { $0.2 >= 0.2 }
                .max(by: { $0.2 < $1.2 })

            if let bestMatch {
                updated.append(HumanTrackBox(
                    id: bestMatch.1.id,
                    boundingBox: detection.boundingBox,
                    confidence: detection.confidence
                ))
                unmatchedExisting.remove(at: bestMatch.0)
            } else {
                updated.append(HumanTrackBox(
                    id: nextTrackID,
                    boundingBox: detection.boundingBox,
                    confidence: detection.confidence
                ))
                nextTrackID += 1
            }
        }

        people = updated.sorted { $0.boundingBox.minX < $1.boundingBox.minX }

        if let selectedTrackID,
           let selected = people.first(where: { $0.id == selectedTrackID }) {
            trackedBoundingBox = selected.boundingBox
            trackingConfidence = selected.confidence
        } else if selectedTrackID != nil {
            self.selectedTrackID = nil
            trackedBoundingBox = nil
            trackingConfidence = 0
            phase = .selecting
        }
    }

    private func applyTrackingResult(_ result: VisionTrackingResult?) {
        guard phase == .tracking else { return }

        guard let result, result.confidence >= 0.12 else {
            consecutiveTrackingMisses += 1
            trackingConfidence = 0
            statusText = "目标暂时被遮挡，正在尝试恢复..."

            if consecutiveTrackingMisses >= 12 {
                phase = .lost
                pause()
                statusText = "追踪丢失，请重新选择剪辑目标"
            }
            return
        }

        consecutiveTrackingMisses = 0
        let smoothed = Self.smoothedBox(
            previous: trackedBoundingBox,
            current: result.boundingBox,
            alpha: 0.42
        )
        trackedBoundingBox = smoothed
        trackingConfidence = result.confidence
        statusText = "目标已锁定，正在持续追踪"

        if let selectedTrackID {
            people = [
                HumanTrackBox(
                    id: selectedTrackID,
                    boundingBox: smoothed,
                    confidence: result.confidence
                )
            ]
        }
    }

    // MARK: - Geometry and orientation

    private static func orientedSize(
        _ naturalSize: CGSize,
        preferredTransform: CGAffineTransform
    ) -> CGSize {
        let transformed = CGRect(
            origin: .zero,
            size: naturalSize
        ).applying(preferredTransform)
        return CGSize(
            width: abs(transformed.width),
            height: abs(transformed.height)
        )
    }

    /// Maps the video's preferred transform to the orientation Vision needs
    /// when it receives the raw, unrotated `CVPixelBuffer`.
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

    private static func intersectionOverUnion(
        _ lhs: CGRect,
        _ rhs: CGRect
    ) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, !intersection.isEmpty else { return 0 }
        let intersectionArea = intersection.width * intersection.height
        let unionArea =
            lhs.width * lhs.height +
            rhs.width * rhs.height -
            intersectionArea
        return unionArea > 0 ? intersectionArea / unionArea : 0
    }

    private static func smoothedBox(
        previous: CGRect?,
        current: CGRect,
        alpha: CGFloat
    ) -> CGRect {
        guard let previous else { return current }
        return CGRect(
            x: previous.minX + (current.minX - previous.minX) * alpha,
            y: previous.minY + (current.minY - previous.minY) * alpha,
            width: previous.width + (current.width - previous.width) * alpha,
            height: previous.height + (current.height - previous.height) * alpha
        )
    }
}

private enum FocusCameraError: LocalizedError {
    case noVideoTrack

    var errorDescription: String? {
        switch self {
        case .noVideoTrack:
            return "所选文件不包含可播放的视频轨道"
        }
    }
}
