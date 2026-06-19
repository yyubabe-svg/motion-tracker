import Foundation
import AVFoundation

/// ViewModel for the dance comparison feature.
/// Handles: practice/ref video upload → normalization → comparison → results.
@MainActor
final class DanceCompareViewModel: ObservableObject {
    enum Step {
        case selectPractice
        case selectReference
        case processing
        case results
    }

    @Published var currentStep: Step = .selectPractice
    @Published var practiceVideo: AVAsset?
    @Published var referenceVideo: AVAsset?
    @Published var comparisonResult: ComparisonResult?
    @Published var evaluationReport: EvaluationReport?
    @Published var htmlReport: String?
    @Published var htmlReportURL: URL?
    @Published var sideBySideVideo: AVAsset?
    @Published var isProcessing = false
    @Published var progressMessage: String = ""
    @Published var progress: Double = 0
    @Published var errorMessage: String?
    @Published var resultWarningMessage: String?
    
    // Dance genre selection (default: choreography)
    @Published var selectedGenre: DanceGenre = .choreography

    // Interactive timeline
    @Published var selectedSegment: ProblemSegment?
    @Published var showSegmentDetail = false

    private let videoNormalizer = VideoNormalizationService()
    private let poseFrameExtractor = PoseFrameExtractionService()
    private let comparisonVideoComposer = ComparisonVideoComposer()
    private var comparisonTask: Task<Void, Never>?
    private var comparisonRunID: UUID?

    // MARK: - Run comparison

    func startComparison() {
        comparisonTask?.cancel()
        comparisonResult = nil
        evaluationReport = nil
        htmlReport = nil
        htmlReportURL = nil
        sideBySideVideo = nil
        errorMessage = nil
        resultWarningMessage = nil
        let runID = UUID()
        comparisonRunID = runID
        comparisonTask = Task { await runComparison(runID: runID) }
    }

    private func runComparison(runID: UUID) async {
        guard let pracVideo = practiceVideo, let refVideo = referenceVideo else { return }
        isProcessing = true
        currentStep = .processing
        progressMessage = "正在对齐视频参数..."
        progress = 0.02

        do {
            try Task.checkCancellation()
            progressMessage = "正在检查视频人物..."
            let refHasMultiplePeople = try await poseFrameExtractor
                .detectsPersistentMultiplePeople(in: refVideo)
            let pracHasMultiplePeople = try await poseFrameExtractor
                .detectsPersistentMultiplePeople(in: pracVideo)
            if refHasMultiplePeople {
                appendResultWarning(
                    "参考视频检测到多人，系统将分析画面中最显著的人物；如身份发生切换，请先使用单人剪辑。"
                )
            }
            if pracHasMultiplePeople {
                appendResultWarning(
                    "练习视频检测到多人，系统将分析画面中最显著的人物；如身份发生切换，请先使用单人剪辑。"
                )
            }
            progress = 0.15

            progressMessage = "正在分析参考视频..."
            let refSeq = try await poseFrameExtractor.extractPoseFrames(
                from: refVideo,
                label: "参考视频"
            ) { value in
                Task { @MainActor [weak self] in self?.progress = 0.15 + value * 0.30 }
            }

            progressMessage = "正在分析练习视频..."
            let pracSeq = try await poseFrameExtractor.extractPoseFrames(
                from: pracVideo,
                label: "练习视频"
            ) { value in
                Task { @MainActor [weak self] in self?.progress = 0.45 + value * 0.30 }
            }

            try validateQuality(refSeq, label: "参考视频")
            try validateQuality(pracSeq, label: "练习视频")

            try Task.checkCancellation()
            progressMessage = "正在进行多维度比对..."
            let genre = selectedGenre
            let scoringTask = Task.detached(priority: .userInitiated) {
                let result = DanceCoach().compare(
                    reference: refSeq,
                    practice: pracSeq,
                    genre: genre
                )
                try Task.checkCancellation()
                let report = DanceCoach.generateReport(
                    from: result,
                    refSequence: refSeq,
                    pracSequence: pracSeq
                )
                try Task.checkCancellation()
                return (result, report)
            }
            let (result, report) = try await withTaskCancellationHandler {
                try await scoringTask.value
            } onCancel: {
                scoringTask.cancel()
            }
            guard comparisonRunID == runID else { return }
            comparisonResult = result
            progress = 0.80

            progressMessage = "正在生成评估报告..."
            evaluationReport = report
            htmlReport = HTMLReportGenerator.generate(result: result, report: report)
            htmlReportURL = try? HTMLReportGenerator.writeFile(result: result, report: report)
            progress = 0.90

            currentStep = .results
            progressMessage = "评分完成，正在生成对比视频..."
            Task {
                await HistoryStore.shared.save(
                    result,
                    report: report,
                    practiceVideo: pracVideo
                )
            }

            do {
                progressMessage = "评分完成，正在标准化并生成对比视频..."
                let (refNorm, pracNorm) = try await videoNormalizer.normalize(
                    ref: refVideo,
                    prac: pracVideo
                )
                let sbsVideo = try await comparisonVideoComposer.createSideBySideVideo(
                    ref: refNorm,
                    prac: pracNorm,
                    alignmentPath: result.alignmentPath
                )
                guard comparisonRunID == runID else { return }
                sideBySideVideo = sbsVideo
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if comparisonRunID == runID {
                    appendResultWarning(
                        "评分结果已生成，但对比视频暂时无法合成：\(error.localizedDescription)"
                    )
                }
            }

            guard comparisonRunID == runID else { return }
            progressMessage = "分析完成"
            progress = 1
        } catch is CancellationError {
            if comparisonRunID == runID {
                currentStep = .selectReference
                progressMessage = ""
                progress = 0
            }
        } catch {
            if comparisonRunID == runID {
                currentStep = .selectReference
                errorMessage = "\(progressMessage.replacingOccurrences(of: "正在", with: ""))失败：\(error.localizedDescription)"
            }
        }
        if comparisonRunID == runID {
            isProcessing = false
            comparisonTask = nil
            comparisonRunID = nil
        }
    }

    // MARK: - Segment

    func selectSegment(_ segment: ProblemSegment) {
        selectedSegment = segment
        showSegmentDetail = true
    }

    private func validateQuality(_ sequence: DanceSequence, label: String) throws {
        let quality = sequence.quality
        guard quality.isUsable else {
            throw ProcessingError.insufficientPoseData(
                label,
                Int((quality.validFrameRatio * 100).rounded()),
                quality.trackedJointCount
            )
        }

        if !quality.isReliable {
            appendResultWarning(
                "\(label)部分动作存在遮挡或出画，结果已按可识别的 \(quality.trackedJointCount) 个关节综合评估。"
            )
        }
    }

    private func appendResultWarning(_ message: String) {
        if let current = resultWarningMessage, !current.isEmpty {
            resultWarningMessage = "\(current)\n\(message)"
        } else {
            resultWarningMessage = message
        }
    }

    // MARK: - Reset

    func cancelComparison() {
        comparisonTask?.cancel()
    }

    func reset() {
        comparisonTask?.cancel()
        comparisonTask = nil
        comparisonRunID = nil
        currentStep = .selectPractice
        practiceVideo = nil
        referenceVideo = nil
        comparisonResult = nil
        evaluationReport = nil
        htmlReport = nil
        htmlReportURL = nil
        sideBySideVideo = nil
        selectedSegment = nil
        showSegmentDetail = false
        isProcessing = false
        progressMessage = ""
        progress = 0
        errorMessage = nil
        resultWarningMessage = nil
        selectedGenre = .choreography
    }
}
