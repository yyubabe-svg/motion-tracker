import Foundation
import Accelerate

// MARK: - Genre Weights

/// 舞种自适应权重配置
struct GenreWeights {
    let powerWeight: Float            // 发力维度在总分中的权重
    let priorityJoints: Set<String>   // 重点关节
    let onsetImportance: Float        // 发力速度加权系数 (1.0=标准)
    let decelImportance: Float        // 制动控制加权系数
    let jerkPeakImportance: Float     // 爆发力峰值加权系数
    let profileImportance: Float      // 发力质感加权系数
    let bounceFocus: Bool             // 是否关注弹震 (hip-hop bounce)
    let extensionPenalty: Bool        // 是否惩罚弯臂弯腿 (jazz)

    static let defaults: [DanceGenre: GenreWeights] = [
        .hiphop: GenreWeights(
            powerWeight: 0.35,
            priorityJoints: ["left_hip", "right_hip", "left_knee", "right_knee", "chest"],
            onsetImportance: 1.3,
            decelImportance: 1.0,
            jerkPeakImportance: 1.2,
            profileImportance: 0.8,
            bounceFocus: true,
            extensionPenalty: false
        ),
        .jazz: GenreWeights(
            powerWeight: 0.20,
            priorityJoints: ["left_wrist", "right_wrist", "left_elbow", "right_elbow", "chest"],
            onsetImportance: 0.8,
            decelImportance: 1.2,
            jerkPeakImportance: 0.9,
            profileImportance: 1.1,
            bounceFocus: false,
            extensionPenalty: true
        ),
        .kpop: GenreWeights(
            powerWeight: 0.25,
            priorityJoints: ["left_wrist", "right_wrist", "left_elbow", "right_elbow", "left_shoulder", "right_shoulder"],
            onsetImportance: 1.2,
            decelImportance: 1.3,
            jerkPeakImportance: 1.3,
            profileImportance: 1.0,
            bounceFocus: false,
            extensionPenalty: false
        ),
        .choreography: GenreWeights(
            powerWeight: 0.25,
            priorityJoints: ["left_wrist", "right_wrist", "left_hip", "right_hip", "chest", "left_shoulder", "right_shoulder"],
            onsetImportance: 1.0,
            decelImportance: 1.0,
            jerkPeakImportance: 1.0,
            profileImportance: 1.0,
            bounceFocus: false,
            extensionPenalty: false
        ),
    ]
}

/// Dance coach core engine: record, compare, score (ported from Python DanceCoach)
/// Covers Step 5: multi-dimensional comparison analysis
final class DanceCoach {
    private let calculator = AngleCalculator(use3D: false) // Vision uses 2D coords

    // MARK: - Comparison Engine (matches Python compare_sequences)

    func compare(reference: DanceSequence, practice: DanceSequence, genre: DanceGenre = .choreography) -> ComparisonResult {
        let joints = DanceSequence.comparisonJoints

        // Ensure both sequences have angle data
        let refHasData = !reference.angleHistories.isEmpty
        let pracHasData = !practice.angleHistories.isEmpty
        guard refHasData, pracHasData else {
            return emptyResult()
        }

        // 1. Per-joint DTW scores
        var jointScores: [String: JointScoreInfo] = [:]
        var refAnglesByJoint: [String: [Float]] = [:]
        var pracAnglesByJoint: [String: [Float]] = [:]
        var continuousRefAnglesByJoint: [String: [Float]] = [:]
        var continuousPracAnglesByJoint: [String: [Float]] = [:]
        var alignmentCandidates: [(coverage: Int, path: [AlignmentPair])] = []

        for joint in joints {
            let refSamples = reference.jointSamples(joint: joint)
            let pracSamples = practice.jointSamples(joint: joint)
            let refSeq = refSamples.map(\.value)
            let pracSeq = pracSamples.map(\.value)
            guard !refSeq.isEmpty, !pracSeq.isEmpty else { continue }

            // Use Sakoe-Chiba window (15% of sequence length) to optimize performance
            let windowSize = Int(Float(max(refSeq.count, pracSeq.count)) * 0.15)
            let (distance, path, perFrame) = DTWMatcher.dtwPath(refSeq, pracSeq, window: windowSize)
            guard !path.isEmpty else { continue }
            let score = DTWMatcher.normalizeScore(distance: distance, seqLength: path.count)

            jointScores[joint] = JointScoreInfo(
                distance: distance,
                score: score,
                perFrameDeviation: perFrame,
                practiceFrameIndices: path.map { pracSamples[$0.1].frameIndex },
                practiceTimestamps: path.map { pracSamples[$0.1].timestamp }
            )
            refAnglesByJoint[joint] = refSeq
            pracAnglesByJoint[joint] = pracSeq
            continuousRefAnglesByJoint[joint] = longestContinuousValues(refSamples)
            continuousPracAnglesByJoint[joint] = longestContinuousValues(pracSamples)
            alignmentCandidates.append((
                coverage: min(refSamples.count, pracSamples.count),
                path: path.map {
                    let refSample = refSamples[$0.0]
                    let pracSample = pracSamples[$0.1]
                    return AlignmentPair(
                        ref: refSample.frameIndex,
                        prac: pracSample.frameIndex,
                        refTime: refSample.timestamp,
                        pracTime: pracSample.timestamp
                    )
                }
            ))
        }

        let alignmentPath = alignmentCandidates.max { $0.coverage < $1.coverage }?.path ?? []

        // 2. Robust movement similarity.
        // A single mistracked or occluded limb should not define the whole dance,
        // so remove one lowest outlier when enough joints are available.
        let sortedJointScores = jointScores.values.map(\.score).sorted()
        let representativeScores = sortedJointScores.count >= 6
            ? Array(sortedJointScores.dropFirst())
            : sortedJointScores
        let rawOverallScore = representativeScores.isEmpty ? 0.0 : vDSP.mean(representativeScores)
        // Missing joints reduce confidence in the comparison. A square-root curve
        // keeps one temporarily occluded limb from dominating while preventing a
        // single visible joint from producing a misleading perfect score.
        let jointCoverage = Float(jointScores.count) / Float(joints.count)
        let overallScore = rawOverallScore * sqrt(jointCoverage)

        // 3. Rhythm analysis via cross-correlation
        let rhythm = analyzeRhythm(reference: reference, practice: practice, joints: joints)

        // 4. Power analysis (Jerk-based 4-dimension)
        let power = analyzePower(
            refAnglesByJoint: continuousRefAnglesByJoint,
            pracAnglesByJoint: continuousPracAnglesByJoint,
            joints: joints,
            genre: genre
        )

        // 5. ROM comparison
        let rom = analyzeROM(
            refAnglesByJoint: refAnglesByJoint,
            pracAnglesByJoint: pracAnglesByJoint,
            joints: joints
        )

        // 6. Posture stability
        let stability = analyzePostureStability(reference: reference, practice: practice)

        // 7. Problem segments
        let problemSegments = findProblemSegments(
            jointScores: jointScores,
            practiceTimestamps: practice.timestamps,
            windowSec: 0.5
        )

        return ComparisonResult(
            overallScore: overallScore,
            danceGenre: genre,
            jointScores: jointScores,
            rhythm: rhythm,
            powerAnalysis: power,
            romComparison: rom,
            postureStability: stability,
            problemSegments: problemSegments,
            alignmentPath: alignmentPath,
            referenceDuration: reference.duration,
            practiceDuration: practice.duration
        )
    }

    // MARK: - Rhythm Analysis

    private func analyzeRhythm(reference: DanceSequence, practice: DanceSequence,
                                joints: [String]) -> RhythmAnalysis {
        // Use angle velocity sequences and cross-correlation
        var correlations: [Float] = []
        var speedRatios: [Float] = []

        for joint in joints {
            let refSeq = longestContinuousValues(reference.jointSamples(joint: joint))
            let pracSeq = longestContinuousValues(practice.jointSamples(joint: joint))
            guard refSeq.count >= 3, pracSeq.count >= 3 else { continue }

            // Compute angle velocities
            let refVel = (1..<refSeq.count).map { abs(refSeq[$0] - refSeq[$0-1]) }
            let pracVel = (1..<pracSeq.count).map { abs(pracSeq[$0] - pracSeq[$0-1]) }

            // Cross-correlation of velocity patterns
            let corr = DTWMatcher.crossCorrelation(refVel, pracVel)
            correlations.append(corr)

            // Speed ratio: count zero-crossings / total frames
            let refZC = zeroCrossingRate(refSeq)
            let pracZC = zeroCrossingRate(pracSeq)
            if refZC > 0.001 { speedRatios.append(pracZC / refZC) }
        }

        let avgCorr = correlations.isEmpty ? 0 : vDSP.mean(correlations)
        let avgSpeedRatio = speedRatios.isEmpty ? 1.0 : vDSP.mean(speedRatios)

        let direction: String = {
            if avgSpeedRatio > 1.15 { return "fast" }
            if avgSpeedRatio < 0.85 { return "slow" }
            return "synced"
        }()

        return RhythmAnalysis(
            crossCorrelation: avgCorr,
            direction: direction,
            speedRatio: avgSpeedRatio,
            confidence: min(Float(1.0), Float(correlations.count) / Float(joints.count))
        )
    }

    private func zeroCrossingRate(_ seq: [Float]) -> Float {
        guard seq.count >= 2 else { return 0 }
        let avg = vDSP.mean(seq)
        let centered = vDSP.add(-avg, seq)
        var crossings: Float = 0
        for i in 1..<centered.count {
            if abs(centered[i] - centered[i-1]) > 2.0, // noise threshold
               (centered[i] > 0) != (centered[i-1] > 0) {
                crossings += 1
            }
        }
        return crossings / Float(centered.count)
    }

    private func longestContinuousValues(_ samples: [JointAngleSample]) -> [Float] {
        guard !samples.isEmpty else { return [] }
        var best: [JointAngleSample] = []
        var current: [JointAngleSample] = []
        for sample in samples {
            if let last = current.last, sample.frameIndex != last.frameIndex + 1 {
                if current.count > best.count { best = current }
                current.removeAll(keepingCapacity: true)
            }
            current.append(sample)
        }
        if current.count > best.count { best = current }
        return best.map(\.value)
    }

    // MARK: - Power Analysis (Jerk 4-Dimension)

    /// 基于 Jerk (加速度变化率) 的四维发力分析
    ///
    /// 子维度:
    ///   1. Peak Jerk Ratio — 爆发力峰值对比 ("够不够炸")
    ///   2. Onset Slope     — 发力速度对比 ("起手快不快")
    ///   3. Decel Quality   — 制动控制对比 ("停得干不干净")
    ///   4. Jerk Profile Similarity — 发力质感一致性 ("发力纹理像不像")
    ///
    /// 标准视频的 Jerk 特征: 窄而高的尖峰 (clean hit)
    /// 用户的 Jerk 特征若: 低而宽 → 发力软; 乱而多 → 失控; 窄而高 → 发力好
    private func analyzePower(refAnglesByJoint: [String: [Float]],
                               pracAnglesByJoint: [String: [Float]],
                               joints: [String],
                               genre: DanceGenre = .choreography) -> [String: PowerInfo] {
        let weights = GenreWeights.defaults[genre] ?? GenreWeights.defaults[.choreography]!
        var result: [String: PowerInfo] = [:]

        for joint in joints {
            guard let refRaw = refAnglesByJoint[joint],
                  let pracRaw = pracAnglesByJoint[joint] else { continue }
            guard refRaw.count >= 5, pracRaw.count >= 5 else { continue }

            let refSmooth = smoothMovingAverage(refRaw, window: 5)
            let pracSmooth = smoothMovingAverage(pracRaw, window: 5)

            // (a) 角速度 (1st derivative)
            let refVel = computeDerivative(refSmooth)
            let pracVel = computeDerivative(pracSmooth)
            let refPeakVel = refVel.map(abs).max() ?? 0
            let pracPeakVel = pracVel.map(abs).max() ?? 0
            let powerRatio = refPeakVel > 0.1 ? pracPeakVel / refPeakVel : 1.0

            // (b) 加速度 (2nd derivative)
            let refAcc = computeDerivative(refVel)
            let pracAcc = computeDerivative(pracVel)

            // (c) Jerk (3rd derivative) — 发力质量核心指标
            let refJerk = computeDerivative(refAcc)
            let pracJerk = computeDerivative(pracAcc)
            let refPeakJerk = refJerk.map(abs).max() ?? 0
            let pracPeakJerk = pracJerk.map(abs).max() ?? 0
            let jerkRatio = refPeakJerk > 0.01 ? pracPeakJerk / refPeakJerk : 1.0

            // (d) 发力速度 (Onset Slope)
            let refOnset = computeOnsetSlope(vel: refVel, acc: refAcc)
            let pracOnset = computeOnsetSlope(vel: pracVel, acc: pracAcc)
            let onsetRatio = refOnset > 0.01 ? pracOnset / refOnset : 1.0

            // (e) 制动质量 (Decel Quality)
            let refDecel = computeDecelQuality(vel: refVel)
            let pracDecel = computeDecelQuality(vel: pracVel)
            let decelRatio = refDecel > 0.01 ? pracDecel / refDecel : 1.0

            // (f) Jerk 曲线相似度 (DTW)
            let profileSim = computeJerkProfileSimilarity(refJerk: refJerk, pracJerk: pracJerk)

            // (g) 四维综合得分 (按舞种加权)。每个子分先归一化到 0...100，
            // 再应用维度权重；重点关节只在报告聚合时提高占比，不能改变单关节满分。
            let scorePeak = min(100.0, max(0, jerkRatio * 100.0))
            let scoreOnset = min(100.0, max(0, onsetRatio * 100.0))
            let scoreDecel = min(100.0, max(0, decelRatio * 100.0))
            let scoreProfile = min(100.0, max(0, profileSim * 100.0))

            let totalWeight = weights.jerkPeakImportance + weights.onsetImportance
                + weights.decelImportance + weights.profileImportance
            let weightedScore =
                scorePeak * weights.jerkPeakImportance
                + scoreOnset * weights.onsetImportance
                + scoreDecel * weights.decelImportance
                + scoreProfile * weights.profileImportance
            let syntheticScore = weightedScore / (totalWeight > 0 ? totalWeight : 1)

            result[joint] = PowerInfo(
                refPeakVelocity: refPeakVel,
                pracPeakVelocity: pracPeakVel,
                powerRatio: powerRatio,

                refPeakJerk: refPeakJerk,
                pracPeakJerk: pracPeakJerk,
                jerkRatio: jerkRatio,

                refOnsetSlope: refOnset,
                pracOnsetSlope: pracOnset,
                onsetRatio: onsetRatio,

                refDecelQuality: refDecel,
                pracDecelQuality: pracDecel,
                decelRatio: decelRatio,

                jerkProfileSimilarity: profileSim,
                syntheticScore: min(100, max(0, syntheticScore))
            )
        }
        return result
    }

    // MARK: - Jerk Analysis Helpers

    /// 简单滑动窗口平均平滑
    private func smoothMovingAverage(_ seq: [Float], window: Int = 5) -> [Float] {
        guard seq.count >= window else { return seq }
        var result = [Float](repeating: 0, count: seq.count)
        let half = window / 2
        for i in 0..<seq.count {
            let start = max(0, i - half)
            let end = min(seq.count, i + half + 1)
            result[i] = vDSP.mean(Array(seq[start..<end]))
        }
        return result
    }

    /// 一阶导数 (中心差分)
    private func computeDerivative(_ seq: [Float]) -> [Float] {
        guard seq.count >= 2 else { return [Float](repeating: 0, count: seq.count) }
        var d = [Float](repeating: 0, count: seq.count)
        for i in 1..<seq.count-1 {
            d[i] = (seq[i+1] - seq[i-1]) / 2
        }
        d[0] = seq[1] - seq[0]
        d[seq.count-1] = seq[seq.count-1] - seq[seq.count-2]
        return d
    }

    /// 发力速度 (Onset Slope)
    /// 从运动起始到峰值加速度的平均上升斜率
    /// 斜率越大 = 发力越爆炸
    private func computeOnsetSlope(vel: [Float], acc: [Float]) -> Float {
        let absVel = vel.map(abs)
        guard let maxVel = absVel.max(), maxVel > 0.1 else { return 0 }
        let threshold: Float = 0.05 * maxVel

        // 找到第一个速度超过阈值的帧 (运动起始)
        guard let onsetStart = absVel.firstIndex(where: { $0 > threshold }) else { return 0 }
        guard onsetStart < acc.count - 1 else { return 0 }

        // 从 onsetStart 开始找加速度峰值
        let accSlice = Array(acc[onsetStart...])
        guard let peakAccEntry = accSlice.enumerated().max(by: { abs($0.element) < abs($1.element) }) else { return 0 }
        let onsetEnd = onsetStart + peakAccEntry.offset

        guard onsetEnd > onsetStart else { return 0 }
        let deltaAcc = acc[onsetEnd] - acc[onsetStart]
        let deltaT = Float(onsetEnd - onsetStart)
        return deltaAcc / max(deltaT, 1.0)
    }

    /// 制动质量 (Decel Quality)
    /// 评估从峰值速度到完全停止的干净程度
    /// - 停得快 + 无overshoot = 好制动
    /// - 停得慢 + 抖动 = 差制动
    private func computeDecelQuality(vel: [Float]) -> Float {
        let absVel = vel.map(abs)
        guard let maxVel = absVel.max(), maxVel > 0.1 else { return 1.0 }

        // 峰值速度位置
        guard let peakIdx = absVel.enumerated().max(by: { $0.element < $1.element })?.offset else { return 1.0 }
        guard peakIdx < vel.count - 2 else { return 1.0 }

        let tail = Array(absVel[peakIdx...])
        let stopThreshold: Float = 0.05 * maxVel

        // 找到降到阈值以下的帧
        guard let stopRelativeIdx = tail.firstIndex(where: { $0 < stopThreshold }) else {
            return 0.3 // 没有完全停止, 制动差
        }
        let stopFrames = stopRelativeIdx

        // 停止后检查抖动 (overshoot / oscillation)
        let afterStop = tail[stopRelativeIdx...]
        var overshoots = 0
        var lastSign: Float = 0
        for v in afterStop {
            let sign = v - stopThreshold > 0 ? Float(1) : (v < 0.01 ? Float(0) : Float(-1))
            if sign != 0 && sign != lastSign && lastSign != 0 {
                overshoots += 1
            }
            if sign != 0 { lastSign = sign }
        }

        let stopScore = 1.0 / (1.0 + Float(stopFrames) / 10.0)
        let overshootPenalty = min(1.0, Float(overshoots) * 0.25)
        return stopScore * (1.0 - overshootPenalty)
    }

    /// Jerk 曲线 DTW 相似度
    /// 比较参考和用户发力曲线的形状一致性
    /// 两条形状相似的 Jerk 曲线 = 发力质感接近
    private func computeJerkProfileSimilarity(refJerk: [Float], pracJerk: [Float]) -> Float {
        guard refJerk.count >= 5, pracJerk.count >= 5 else { return 0.5 }
        let (distance, _, _) = DTWMatcher.dtwPath(refJerk, pracJerk)
        let avgLen = (refJerk.count + pracJerk.count) / 2
        guard avgLen > 0 else { return 0.5 }
        let normDist = distance / Float(avgLen)
        // sigmoid-like mapping: 低距离 → 高相似度
        return 1.0 / (1.0 + normDist / 500.0)
    }

    // MARK: - ROM Analysis

    private func analyzeROM(refAnglesByJoint: [String: [Float]],
                             pracAnglesByJoint: [String: [Float]],
                             joints: [String]) -> [String: ROMInfo] {
        var result: [String: ROMInfo] = [:]
        for joint in joints {
            guard let refAngles = refAnglesByJoint[joint],
                  let pracAngles = pracAnglesByJoint[joint] else { continue }
            let refROM = (refAngles.max() ?? 0) - (refAngles.min() ?? 0)
            let pracROM = (pracAngles.max() ?? 0) - (pracAngles.min() ?? 0)
            result[joint] = ROMInfo(
                refROM: refROM,
                pracROM: pracROM,
                ratio: refROM > 0.1 ? pracROM / refROM : 1
            )
        }
        return result
    }

    // MARK: - Posture Stability

    /// Uses postureHistories for per-frame posture stability comparison
    /// Falls back to empty result (score=100) when posture data is unavailable
    private func analyzePostureStability(reference: DanceSequence, practice: DanceSequence)
    -> [String: StabilityInfo] {
        let metrics = ["head_tilt", "body_lean", "shoulder_tilt", "hip_tilt"]

        // Extract posture metrics from stored postureHistories
        func extractPosture(_ seq: DanceSequence) -> [String: [Float]] {
            guard !seq.postureHistories.isEmpty else { return [:] }
            var dict: [String: [Float]] = [:]
            for metric in metrics {
                dict[metric] = seq.postureHistories.compactMap { $0[metric] }
            }
            return dict
        }

        let refPosture = extractPosture(reference)
        let pracPosture = extractPosture(practice)

        var result: [String: StabilityInfo] = [:]
        for metric in metrics {
            let refArr = refPosture[metric] ?? []
            let pracArr = pracPosture[metric] ?? []
            guard refArr.count >= 5, pracArr.count >= 5 else { continue }
            let (score, offset, std) = DTWMatcher.relativeStability(refArr: refArr, pracArr: pracArr)
            result[metric] = StabilityInfo(score: score, meanOffset: offset, pracStd: std)
        }
        return result
    }

    // MARK: - Problem Segments

    private func findProblemSegments(jointScores: [String: JointScoreInfo],
                                      practiceTimestamps: [TimeInterval],
                                      windowSec: TimeInterval,
                                      topN: Int = 5) -> [ProblemSegment] {
        // Aggregate per-frame deviations across all joints
        guard !practiceTimestamps.isEmpty else { return [] }

        let maxFrames = practiceTimestamps.count
        var perFrameAgg = [Float](repeating: 0, count: maxFrames)
        var frameCount = [Int](repeating: 0, count: maxFrames)

        for (_, info) in jointScores {
            let frameIndices = info.practiceFrameIndices
                ?? Array(info.perFrameDeviation.indices)
            var jointDeviations: [Int: [Float]] = [:]
            for (offset, dev) in info.perFrameDeviation.enumerated() {
                guard offset < frameIndices.count else { break }
                let frameIdx = frameIndices[offset]
                guard frameIdx < maxFrames else { break }
                jointDeviations[frameIdx, default: []].append(dev)
            }
            for (frameIdx, deviations) in jointDeviations {
                perFrameAgg[frameIdx] += vDSP.mean(deviations)
                frameCount[frameIdx] += 1
            }
        }

        // Average across joints
        perFrameAgg = perFrameAgg.enumerated().map { (offset, element) in
            frameCount[offset] > 0 ? element / Float(frameCount[offset]) : 0.0
        }

        // Sliding window
        let positiveDeltas = zip(practiceTimestamps.dropFirst(), practiceTimestamps)
            .map { $0.0 - $0.1 }
            .filter { $0 > 0 }
            .sorted()
        let medianDelta = positiveDeltas.isEmpty
            ? 0.1
            : positiveDeltas[positiveDeltas.count / 2]
        let windowFrames = max(1, Int((windowSec / medianDelta).rounded()))
        var segments: [(start: Int, end: Int, avgDev: Float)] = []

        var s = 0
        while s + windowFrames <= maxFrames {
            let window = perFrameAgg[s..<s+windowFrames]
            let knownValues = window.indices.compactMap {
                frameCount[$0] > 0 ? perFrameAgg[$0] : nil
            }
            if knownValues.count * 2 >= windowFrames {
                segments.append((s, s + windowFrames, vDSP.mean(knownValues)))
            }
            s += max(1, windowFrames / 2) // 50% overlap
        }

        // Sort by deviation descending
        segments.sort { $0.avgDev > $1.avgDev }

        // Take top N non-overlapping
        var selected: [ProblemSegment] = []
        for seg in segments {
            let startTime = practiceTimestamps[min(seg.start, practiceTimestamps.count-1)]
            let endTime = practiceTimestamps[min(seg.end - 1, practiceTimestamps.count-1)]
            let severity = ProblemSegment.Severity.classify(seg.avgDev)
            let candidate = ProblemSegment(startTime: startTime, endTime: endTime,
                                            avgDeviation: seg.avgDev, severity: severity)

            // No overlap check
            let overlaps = selected.contains { seg2 in
                candidate.startTime < seg2.endTime && seg2.startTime < candidate.endTime
            }
            if !overlaps {
                selected.append(candidate)
                if selected.count >= topN { break }
            }
        }

        return selected
    }

    // MARK: - Training Suggestions (ported from print_dance_report logic)

    /// Generates a structured multi-dimension evaluation report.
    static func generateReport(from result: ComparisonResult,
                               refSequence: DanceSequence,
                               pracSequence: DanceSequence) -> EvaluationReport {

        // ─── Dimension 1: 动作标准度 (Movement Accuracy) ───
        let accuracyScore = result.overallScore
        let jointDetails = result.jointScores.map { ($0.key, $0.value.score) }
            .sorted { $0.1 < $1.1 }
        let worstJoints = jointDetails.prefix(3)

        var accuracyFeedback = ""
        var accuracySuggestions: [String] = []
        if accuracyScore >= 82 {
            accuracyFeedback = "整体动作结构清晰，关键方向和身体框架与参考较一致。"
        } else if accuracyScore >= 65 {
            let names = worstJoints.map { $0.0.replacingOccurrences(of: "_", with: " ") }
            accuracyFeedback = "整体动作方向基本正确，\(names.joined(separator: "、"))与参考存在一些差异，但不影响主要舞蹈表达。"
            accuracySuggestions.append("可针对\(names.first ?? "局部动作")做分解练习，优先对齐关键动作方向，不必逐帧复制所有角度。")
        } else {
            let names = worstJoints.map { $0.0.replacingOccurrences(of: "_", with: " ") }
            accuracyFeedback = "部分关键动作方向还不稳定，\(names.joined(separator: "、"))可进一步明确，但仍应结合节奏和质感整体提升。"
            accuracySuggestions.append("建议按音乐小节慢速跟练，先抓住重拍、身体朝向和动作路径，再逐步补充局部细节。")
        }

        // ─── Dimension 2: 发力质量 (Power Quality, Jerk-based) ───
        let priorityJoints = GenreWeights.defaults[result.danceGenre]?.priorityJoints ?? []
        let weightedPower = result.powerAnalysis.reduce(
            into: (score: Float(0), weight: Float(0))
        ) { partial, entry in
            let jointWeight: Float = priorityJoints.contains(entry.key) ? 1.15 : 1.0
            partial.score += entry.value.syntheticScore * jointWeight
            partial.weight += jointWeight
        }
        let avgSynthetic = weightedPower.weight > 0
            ? weightedPower.score / weightedPower.weight
            : 0
        let powerScore = min(100, max(0, avgSynthetic))

        // 按发力问题分类
        var weakPeakJoints: [String] = []
        var slowOnsetJoints: [String] = []
        var poorDecelJoints: [String] = []
        var weakProfileJoints: [String] = []

        for (joint, info) in result.powerAnalysis {
            let name = joint.replacingOccurrences(of: "_", with: " ")
            if info.jerkRatio < 0.6 { weakPeakJoints.append(name) }
            if info.onsetRatio < 0.6 { slowOnsetJoints.append(name) }
            if info.decelRatio < 0.6 { poorDecelJoints.append(name) }
            if info.jerkProfileSimilarity < 0.42 { weakProfileJoints.append(name) }
        }

        var powerFeedback = ""
        var powerSuggestions: [String] = []
        if powerScore >= 82 {
            powerFeedback = "发力层次清楚，动作启动、能量释放和收力控制较完整。"
        } else if powerScore >= 62 {
            var issues: [String] = []
            if !weakPeakJoints.isEmpty { issues.append("\(weakPeakJoints.joined(separator: "、"))重拍能量可以更集中") }
            if !slowOnsetJoints.isEmpty { issues.append("\(slowOnsetJoints.joined(separator: "、"))动作启动可以更果断") }
            if !poorDecelJoints.isEmpty { issues.append("\(poorDecelJoints.joined(separator: "、"))动作末端可以收得更明确") }
            if !weakProfileJoints.isEmpty { issues.append("能量释放层次与参考存在差异") }
            powerFeedback = issues.isEmpty
                ? "整体发力具备一定层次，可继续加强重拍和动作末端的控制。"
                : "整体发力基本成立，可进一步改善：\(issues.joined(separator: "；"))。"
            if !weakPeakJoints.isEmpty {
                powerSuggestions.append("加强\(weakPeakJoints.first ?? "相关关节")的爆发力训练——快速收缩-停顿-放松循环练习。")
            }
            if !slowOnsetJoints.isEmpty {
                powerSuggestions.append("专注'预发力'意识：在动作开始前0.1秒肌肉已预先紧张，而不是动作开始后才发力。")
            }
            if !poorDecelJoints.isEmpty {
                powerSuggestions.append("练习制动控制：快速动作到极限位置时主动收紧肌肉hold住，避免惯性甩出去。")
            }
        } else {
            var issues: [String] = []
            if !weakPeakJoints.isEmpty { issues.append("重拍能量不够集中") }
            if !slowOnsetJoints.isEmpty { issues.append("动作启动稍慢") }
            if !poorDecelJoints.isEmpty { issues.append("收力控制不够明确") }
            if !weakProfileJoints.isEmpty { issues.append("能量释放方式与参考差异较大") }
            powerFeedback = "当前发力层次还不够鲜明。\(issues.joined(separator: "、"))，可从重拍和动作末端控制开始改善。"
            powerSuggestions.append("加入核心稳定和短促爆发练习，并在音乐重拍处练习“启动-命中-收住”的完整发力过程。")
            powerSuggestions.append("慢速跟练：将参考视频放慢至50%，专注于每个发力点的肌肉紧张/放松时机。")
        }
        // 舞种专项建议
        let genre = result.danceGenre
        if genre == .hiphop && !weakPeakJoints.isEmpty {
            powerSuggestions.append("Hiphop建议重点练习'胸腔+膝盖'的弹簧反弹发力——bounce不是软上下，而是有控制的蓄力-释放。")
        } else if genre == .kpop && !poorDecelJoints.isEmpty {
            powerSuggestions.append("K-pop强调定点(Hit)的干净利落——每次定点前用'急刹车'意象，想象动作末端有一堵墙。")
        } else if genre == .jazz && !weakPeakJoints.isEmpty {
            powerSuggestions.append("Jazz的发力讲究延伸感——在峰值发力后继续保持延长0.2秒的线条，避免'点到即止'。")
        }

        // ─── Dimension 3: 动作幅度 (Range of Motion) ───
        let romRatios = result.romComparison.values.map { $0.ratio }
        let avgROMRatio = romRatios.isEmpty ? 0 : vDSP.mean(romRatios)
        let romScores = romRatios.compactMap { ratio -> Float? in
            guard ratio > 0 else { return nil }
            return min(ratio, 1 / ratio) * 100
        }
        let romScore = romScores.isEmpty ? 0 : vDSP.mean(romScores)
        let smallROMJoints = result.romComparison.filter { $0.value.ratio < 0.62 }
            .map { $0.key.replacingOccurrences(of: "_", with: " ") }

        var romFeedback = ""
        var romSuggestions: [String] = []
        if romRatios.isEmpty {
            romFeedback = "有效关节数据不足，暂时无法评估动作幅度。"
        } else if avgROMRatio >= 0.85 && avgROMRatio <= 1.18 {
            romFeedback = "动作幅度充分，各关节活动范围与参考一致，视觉冲击力好。"
        } else if avgROMRatio > 1.18 {
            romFeedback = "部分动作幅度明显大于参考，需要确认是否存在过度伸展或识别抖动。"
            romSuggestions.append("对照参考视频检查动作末端，避免为了放大动作而破坏控制和节奏。")
        } else if avgROMRatio >= 0.65 {
            romFeedback = "整体幅度能够表达动作，\(smallROMJoints.joined(separator: "、"))仍有继续打开空间。"
            romSuggestions.append("练习时有意'放大'\(smallROMJoints.first ?? "四肢")动作至超出舒适区20%，录制后回看对比差距。")
        } else {
            romFeedback = "部分动作幅度偏保守，\(smallROMJoints.joined(separator: "、"))可尝试延伸得更充分，让整体画面更舒展。"
            romSuggestions.append("先不跟音乐，放慢做'极限幅度'练习——每次做到最大活动范围并保持2秒，建立身体记忆。")
        }

        // ─── Dimension 4: 舞蹈质感 (Texture) ───
        var allAngleSeries: [[Float]] = []
        for joint in ["left_elbow", "right_elbow", "left_shoulder", "right_shoulder",
                       "left_knee", "right_knee", "left_hip", "right_hip"] {
            let seq = pracSequence.angleSequence(joint: joint)
            if seq.count >= 5 { allAngleSeries.append(seq) }
        }
        let smoothnessScores = allAngleSeries.map { DTWMatcher.smoothnessScore($0) }
        let avgSmoothness = smoothnessScores.isEmpty ? 0 : vDSP.mean(smoothnessScores)
        // RTM-based grading: lower jerk = smoother
        let smoothnessScore = min(100, avgSmoothness)
        let powerProfileScores = result.powerAnalysis.values.map {
            min(100, max(0, $0.jerkProfileSimilarity * 100))
        }
        let powerProfileScore = powerProfileScores.isEmpty
            ? smoothnessScore
            : vDSP.mean(powerProfileScores)
        let stabilityScores = result.postureStability.values.map { min(100, max(0, $0.score)) }
        let stabilityScore = stabilityScores.isEmpty ? 0 : vDSP.mean(stabilityScores)

        // 舞蹈质感关注连续性、能量纹理和身体控制，而不是逐帧姿势复制。
        let textureScore = smoothnessScore * 0.55
            + powerProfileScore * 0.20
            + stabilityScore * 0.25

        var smoothFeedback = ""
        var smoothSuggestions: [String] = []
        if textureScore >= 82 {
            smoothFeedback = "动作衔接、能量变化和身体控制较自然，整体舞蹈质感完整。"
        } else if textureScore >= 62 {
            smoothFeedback = "整体质感已经建立，部分动作过渡和能量连接还可以更连贯、更有层次。"
            smoothSuggestions.append("专注'动作之间的呼吸'——每个动作结束时保持惯性流动至下一个动作起点，避免僵硬停顿。")
        } else {
            smoothFeedback = "动作之间的能量连接还不够稳定，可减少逐个摆姿势的感觉，增强连续的身体律动。"
            smoothSuggestions.append("建议先跟慢速音乐练习动作串，将注意力放在'下一个动作的预备'而非当前动作的精确位置。")
        }

        // ─── Dimension 5: 节奏同步 (Rhythm Sync) ───
        let rawPatternScore = min(100, max(0, (result.rhythm.crossCorrelation + 1) * 50))
        let patternScore = 100 - (100 - rawPatternScore) * 0.8
        let tempoScore = max(0, 100 - abs(result.rhythm.speedRatio - 1) * 120)
        let rawRhythmScore = patternScore * 0.65 + tempoScore * 0.35
        let rhythmReliability = min(1, max(0, result.rhythm.confidence))
        let rhythmScore = rawRhythmScore * rhythmReliability
        let speedPercent = Int(result.rhythm.speedRatio * 100)

        var rhythmFeedback = ""
        var rhythmSuggestions: [String] = []
        if result.rhythm.direction == "synced" && rhythmScore >= 78 {
            rhythmFeedback = "节奏与音乐/参考高度同步，动作节拍感好。"
        } else if result.rhythm.direction == "fast" {
            rhythmFeedback = "整体节奏偏快（\(speedPercent)%），容易抢拍或动作完成不充分就切换到下一个。"
            rhythmSuggestions.append("刻意压住速度，每个动作做到位再换。可以听节拍器练习，将速度调到参考的90%适应'慢下来'的感觉。")
        } else if result.rhythm.direction == "slow" {
            rhythmFeedback = "整体节奏偏慢（\(speedPercent)%），跟不上节拍，动作转换滞后。"
            rhythmSuggestions.append("从比原速慢20%开始逐步提速，重点缩短'动作之间的犹豫时间'。")
        } else {
            rhythmFeedback = "节奏不稳定，时快时慢，缺乏一致的节拍感。"
            rhythmSuggestions.append("建议从最基本的节拍训练开始：听音乐先只做脚步，等脚步稳定后再加手臂。")
        }

        let dimensions = [
            DimensionScore(name: "动作标准度", score: accuracyScore,
                           label: gradeLabel(accuracyScore),
                           feedback: accuracyFeedback,
                           suggestions: accuracySuggestions),
            DimensionScore(name: "发力质量", score: powerScore,
                           label: gradeLabel(powerScore),
                           feedback: powerFeedback,
                           suggestions: powerSuggestions),
            DimensionScore(name: "动作幅度", score: romScore,
                           label: gradeLabel(romScore),
                           feedback: romFeedback,
                           suggestions: romSuggestions),
            DimensionScore(name: "舞蹈质感", score: textureScore,
                           label: gradeLabel(textureScore),
                           feedback: smoothFeedback,
                           suggestions: smoothSuggestions),
            DimensionScore(name: "节奏同步", score: rhythmScore,
                           label: gradeLabel(rhythmScore),
                           feedback: rhythmFeedback,
                           suggestions: rhythmSuggestions),
        ]

        let dimensionWeights: [String: Float] = [
            "动作标准度": 0.15,
            "发力质量": 0.25,
            "动作幅度": 0.15,
            "舞蹈质感": 0.25,
            "节奏同步": 0.20,
        ]
        let overall = dimensions.reduce(Float(0)) {
            $0 + $1.score * (dimensionWeights[$1.name] ?? 0)
        }

        // ─── Build summary ───
        let criticalDims = dimensions.filter { $0.score < 55 }.sorted { $0.score < $1.score }
        let strongDims = dimensions.filter { $0.score >= 82 }.sorted { $0.score > $1.score }

        var criticalIssues: [String] = []
        var strengths: [String] = []
        let weakest = dimensions.min(by: { $0.score < $1.score })
        let summary = buildCoachSummary(dimensions: dimensions, result: result)

        for dim in criticalDims {
            criticalIssues.append("\(dim.name) \(Int(dim.score))分：\(dim.feedback)")
        }
        if let weakest = weakest {
            criticalIssues.insert("今日主线：\(dailyTrainingTask(for: weakest, result: result))", at: 0)
        }
        for dim in strongDims {
            strengths.append("\(dim.name) \(Int(dim.score))分：表现良好")
        }

        if strengths.isEmpty {
            strengths.append("整体能力较均衡，可优先围绕音乐表达和个人舞蹈质感继续打磨。")
        }

        return EvaluationReport(
            dimensions: dimensions,
            overallScore: overall,
            overallSummary: summary,
            criticalIssues: criticalIssues,
            strengths: strengths
        )
    }

    /// Legacy wrapper for backward compatibility
    static func generateSuggestions(from result: ComparisonResult) -> [String] {
        var suggestions: [String] = []
        let sortedJoints = result.jointScores.sorted { $0.value.score < $1.value.score }
        if let worst = sortedJoints.first, worst.value.score < 50 {
            suggestions.append("可优先练习 '\(worst.key.replacingOccurrences(of: "_", with: " "))'，让关键动作路径更清楚。")
        }
        if result.rhythm.direction == "fast" {
            suggestions.append("节奏偏快（\(Int(result.rhythm.speedRatio * 100))%），建议跟着节拍器放慢练习。")
        } else if result.rhythm.direction == "slow" {
            suggestions.append("节奏偏慢（\(Int(result.rhythm.speedRatio * 100))%），尝试加快动作切换速度。")
        }
        for (joint, power) in result.powerAnalysis where power.powerRatio < 0.6 {
            suggestions.append("'\(joint)' 爆发力不足（\(Int(power.powerRatio * 100))%），注意发力速度和幅度。")
        }
        for (joint, rom) in result.romComparison where rom.ratio < 0.6 {
            suggestions.append("'\(joint)' 动作幅度偏小（\(Int(rom.ratio * 100))%），尝试加大摆动幅度。")
        }
        for (metric, info) in result.postureStability where info.meanOffset > 10 {
            suggestions.append("'\(metric)' 姿态偏移 \(Int(info.meanOffset))°，回看参考视频的躯干/头部位置。")
        }
        if let worst = result.problemSegments.first, worst.avgDeviation > 30 {
            suggestions.append("第 \(String(format: "%.1f", worst.startTime))s-\(String(format: "%.1f", worst.endTime))s 段偏差最大（\(Int(worst.avgDeviation))°），建议拆出反复练习。")
        }
        if suggestions.isEmpty {
            suggestions.append("整体表现不错！继续保持，可尝试提升动作细节的一致性。")
        }
        return suggestions
    }

    private static func gradeLabel(_ score: Float) -> String {
        score >= 88 ? "优秀" : score >= 75 ? "良好" : score >= 55 ? "有潜力" : "继续打磨"
    }

    private static func buildCoachSummary(dimensions: [DimensionScore],
                                          result: ComparisonResult) -> String {
        guard let weakest = dimensions.min(by: { $0.score < $1.score }) else {
            return "这次先完成一次有效录制。下一步上传更清晰的单人全身视频，AI 教练会帮你找出最值得练的动作。"
        }
        let strongest = dimensions.max(by: { $0.score < $1.score })
        let highlight = strongest.map {
            "亮点是\($0.name)已经有基础（\(Int($0.score))分）"
        } ?? "你已经完成了一次完整练习"
        let problem = "最大问题是\(weakest.name)（\(Int(weakest.score))分）"
        let segment = segmentPhrase(result)
        let reason: String
        switch weakest.name {
        case "节奏同步":
            if result.rhythm.direction == "slow" {
                reason = "动作转换比参考慢，后面的手臂和身体重心会被连锁拖住"
            } else if result.rhythm.direction == "fast" {
                reason = "你容易提前抢拍，动作还没完成就切到下一个点"
            } else {
                reason = "节拍点不够稳定，动作在重拍上的命中感会变弱"
            }
        case "发力质量":
            reason = "启动、命中和收住没有形成清楚层次，所以同样的动作看起来不够干净"
        case "动作幅度":
            reason = "动作末端没有完全打开，画面张力和参考视频之间会有明显差距"
        case "舞蹈质感":
            reason = "动作之间的能量连接还不够顺，容易像在逐个摆姿势"
        default:
            reason = "关键动作路径还不够稳定，局部角度偏差会影响整体观感"
        }
        let task = dailyTrainingTask(for: weakest, result: result)
        let expectedLift = weakest.score < 55 ? "如果今天只把这个点练顺，下一次会更容易看到明显涨分。" : "这个点修正后，整体观感会更接近参考。"
        return "\(highlight)。\(problem)\(segment)。原因是\(reason)。今天别整首反复跳，\(task)。\(expectedLift)"
    }

    private static func dailyTrainingTask(for dimension: DimensionScore,
                                          result: ComparisonResult) -> String {
        let targetSegment: String
        if let segment = result.problemSegments.first {
            targetSegment = "第 \(String(format: "%.1f", segment.startTime))s-\(String(format: "%.1f", segment.endTime))s"
        } else {
            targetSegment = "副歌前 8 拍"
        }

        switch dimension.name {
        case "节奏同步":
            return "只练\(targetSegment)：先数拍 3 遍，再跟音乐原速 5 遍，目标是每个重拍都踩准。"
        case "发力质量":
            return "只练\(targetSegment)：每个发力点做“启动-命中-收住”，每遍结束后停 1 秒确认动作干净。"
        case "动作幅度":
            return "只练\(targetSegment)：先慢速把动作末端打开到位，再回到音乐速度录一次对比。"
        case "舞蹈质感":
            return "只练\(targetSegment)：把注意力放在动作之间的连接，不要急着定格，保持身体能量流动。"
        default:
            return "只练\(targetSegment)：放慢到 70% 速度，对齐身体朝向和手脚路径后再回到原速。"
        }
    }

    private static func segmentPhrase(_ result: ComparisonResult) -> String {
        guard let segment = result.problemSegments.first else { return "" }
        return "，尤其是第 \(String(format: "%.1f", segment.startTime))s-\(String(format: "%.1f", segment.endTime))s"
    }

    private func emptyResult() -> ComparisonResult {
        ComparisonResult(
            overallScore: 0,
            danceGenre: .choreography,
            jointScores: [:],
            rhythm: RhythmAnalysis(crossCorrelation: 0, direction: "unknown", speedRatio: 1, confidence: 0),
            powerAnalysis: [:], romComparison: [:],
            postureStability: [:], problemSegments: [],
            alignmentPath: [], referenceDuration: 0, practiceDuration: 0
        )
    }
}
