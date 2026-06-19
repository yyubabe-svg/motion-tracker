import Foundation
import Accelerate

/// Dynamic Time Warping for sequence matching (ported from Python DTWMatcher)
struct DTWMatcher {

    // MARK: - DTW Core

    /// Calculate DTW distance between two sequences with Sakoe-Chiba window
    static func dtwDistance(_ seq1: [Float], _ seq2: [Float], window: Int? = nil) -> Float {
        guard !seq1.isEmpty, !seq2.isEmpty else { return .infinity }
        let n = seq1.count, m = seq2.count
        let w = max(window ?? max(n, m), abs(n - m))
        
        var dtw = [Float](repeating: .infinity, count: (n + 1) * (m + 1))
        dtw[0] = 0

        for i in 1...n {
            if i % 64 == 0, Task.isCancelled { return .infinity }
            let start = max(1, i - w)
            let end = min(m, i + w)
            for j in start...end {
                let cost = abs(seq1[i-1] - seq2[j-1])
                let idx = i * (m + 1) + j
                let up = dtw[(i-1) * (m + 1) + j]
                let left = dtw[i * (m + 1) + (j-1)]
                let diag = dtw[(i-1) * (m + 1) + (j-1)]
                dtw[idx] = cost + min(up, left, diag)
            }
        }
        return dtw[n * (m + 1) + m]
    }

    /// DTW path + per-frame deviation with Sakoe-Chiba window
    static func dtwPath(_ seq1: [Float], _ seq2: [Float], window: Int? = nil) -> (Float, [(Int, Int)], [Float]) {
        let n = seq1.count, m = seq2.count
        guard n > 0, m > 0 else { return (0, [], []) }
        let w = max(window ?? max(n, m), abs(n - m))

        var dtw = [Float](repeating: .infinity, count: (n + 1) * (m + 1))
        dtw[0] = 0

        for i in 1...n {
            if i % 64 == 0, Task.isCancelled { return (.infinity, [], []) }
            let start = max(1, i - w)
            let end = min(m, i + w)
            for j in start...end {
                let cost = abs(seq1[i-1] - seq2[j-1])
                let idx = i * (m + 1) + j
                dtw[idx] = cost + min(dtw[(i-1) * (m + 1) + j],
                                      dtw[i * (m + 1) + (j-1)],
                                      dtw[(i-1) * (m + 1) + (j-1)])
            }
        }

        // Backtrack
        var path: [(Int, Int)] = []
        var i = n, j = m
        while i > 0 || j > 0 {
            path.append((max(0, i - 1), max(0, j - 1)))
            if i == 0 { j -= 1 }
            else if j == 0 { i -= 1 }
            else {
                let minPrev = min(dtw[(i-1)*(m+1)+j], dtw[i*(m+1)+(j-1)], dtw[(i-1)*(m+1)+(j-1)])
                if minPrev == dtw[(i-1)*(m+1)+(j-1)] { i -= 1; j -= 1 }
                else if minPrev == dtw[(i-1)*(m+1)+j] { i -= 1 }
                else { j -= 1 }
            }
        }
        path.reverse()

        let perFrameDev = path.map { abs(seq1[$0.0] - seq2[$0.1]) }
        return (dtw[n * (m + 1) + m], path, perFrameDev)
    }

    // MARK: - Score Normalization

    /// Converts average angular deviation into a tolerant 0-100 similarity score.
    ///
    /// Vision pose points naturally fluctuate with camera angle, clothing, partial
    /// occlusion, and body proportions. A hard quadratic penalty made one noisy
    /// joint dominate the evaluation. The soft curve below reserves a small noise
    /// allowance and then decreases gradually instead of reaching zero at 60°.
    static func normalizeScore(distance: Float, seqLength: Int) -> Float {
        guard seqLength > 0 else { return 0 }
        let avgDev = distance / Float(seqLength)
        
        // Increase noise allowance from 6.0 to 10.0 degrees
        // Vision detection naturally has ~8-12° jitter
        let effectiveDeviation = max(0, avgDev - 10.0)
        
        // Soften the penalty curve: 
        // 1. Increase denominator (55.0 -> 75.0) to slow down score drop
        // 2. Reduce power (1.45 -> 1.2) to make the curve flatter
        let normalized = Double(effectiveDeviation) / 75.0
        let score = 100.0 / (1.0 + pow(normalized, 1.2))
        
        return Float(min(100.0, max(0.0, score)))
    }

    // MARK: - Smoothness Score

    /// Smoothness score: lower jerk variation = smoother
    static func smoothnessScore(_ angles: [Float]) -> Float {
        guard angles.count >= 3 else { return 100 }
        var jerks: [Float] = []
        for i in 1..<angles.count-1 {
            let j = abs(angles[i+1] - 2*angles[i] + angles[i-1])
            jerks.append(j)
        }
        let meanSquare: Float = vDSP.mean(vDSP.multiply(jerks, jerks))
        let rmsJerk = sqrt(max(0, meanSquare))
        return min(100.0, 100.0 / (1.0 + rmsJerk / 500.0))
    }

    // MARK: - Relative Stability

    /// Relative stability analysis with offset correction.
    ///
    /// Python bug: Only compared std deviations, missed mean offset.
    ///   ref head_tilt ≈ 0°±2°, practice head_tilt ≈ 15°±2° → scored high (stds match)
    ///   ✅ Fix: penalty = min(1.0, meanOffset/20), combined = stdRatio × (1 - penalty×0.4) × 100
    static func relativeStability(refArr: [Float], pracArr: [Float]) -> (score: Float, meanOffset: Float, pracStd: Float) {
        guard refArr.count >= 5, pracArr.count >= 5 else { return (100, 0, 0) }

        let refAvg = vDSP.mean(refArr)
        let pracAvg = vDSP.mean(pracArr)
        let refStd = {
            let m = refAvg
            let v = vDSP.mean(vDSP.multiply(refArr, refArr)) - m * m
            return sqrt(max(0, v))
        }()
        let pracStd = {
            let m = pracAvg
            let v = vDSP.mean(vDSP.multiply(pracArr, pracArr)) - m * m
            return sqrt(max(0, v))
        }()

        let safeRefStd = max(refStd, 0.01)

        // Std ratio component
        let stdRatio: Float
        if refStd < 0.01, pracStd < 0.01 {
            stdRatio = 1
        } else {
            stdRatio = min(safeRefStd, pracStd) / max(safeRefStd, pracStd)
        }

        // Mean offset penalty
        let meanOffset = abs(pracAvg - refAvg)
        let meanPenalty: Float = min(1.0, meanOffset / 20.0)

        // Combined: std ratio weighted 60%, mean offset penalty 40%
        let combinedScore = stdRatio * (1.0 - meanPenalty * 0.4) * 100.0
        return (Float(combinedScore), meanOffset, pracStd)
    }

    // MARK: - Cross-Correlation for rhythm analysis

    /// Cross-correlation between two sequences for rhythm analysis.
    /// Returns normalized correlation (-1 to 1)
    static func crossCorrelation(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count >= 3, b.count >= 3 else { return 0 }
        let n = min(a.count, b.count)
        let aSlice = Array(a[..<n]), bSlice = Array(b[..<n])

        let aMean = vDSP.mean(aSlice), bMean = vDSP.mean(bSlice)
        let aCentered = vDSP.add(-aMean, aSlice)
        let bCentered = vDSP.add(-bMean, bSlice)

        let numerator = vDSP.dot(aCentered, bCentered)
        let denomA = sqrt(vDSP.dot(aCentered, aCentered))
        let denomB = sqrt(vDSP.dot(bCentered, bCentered))
        guard denomA > 0.01, denomB > 0.01 else { return 0 }

        return numerator / (denomA * denomB)
    }
}
