import Foundation

enum DanceGenre: String, CaseIterable, Codable {
    case hiphop
    case jazz
    case kpop
    case choreography

    var displayName: String {
        switch self {
        case .hiphop: return "Hip-hop"
        case .jazz: return "Jazz"
        case .kpop: return "K-pop"
        case .choreography: return "编舞"
        }
    }
}

struct AlignmentPair: Codable, Equatable {
    let ref: Int
    let prac: Int
    let refTime: TimeInterval?
    let pracTime: TimeInterval?
}

struct JointScoreInfo: Codable, Equatable {
    let distance: Float
    let score: Float
    let perFrameDeviation: [Float]
    let practiceFrameIndices: [Int]
    let practiceTimestamps: [TimeInterval]

    func averageDeviation(from startTime: TimeInterval, to endTime: TimeInterval) -> Float? {
        let values = perFrameDeviation.enumerated().compactMap { index, deviation -> Float? in
            guard practiceTimestamps.indices.contains(index) else { return nil }
            let timestamp = practiceTimestamps[index]
            return timestamp >= startTime && timestamp <= endTime ? deviation : nil
        }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Float(values.count)
    }
}

struct RhythmAnalysis: Codable, Equatable {
    let crossCorrelation: Float
    let direction: String
    let speedRatio: Float
    let confidence: Float
}

struct PowerInfo: Codable, Equatable {
    let refPeakVelocity: Float
    let pracPeakVelocity: Float
    let powerRatio: Float
    let refPeakJerk: Float
    let pracPeakJerk: Float
    let jerkRatio: Float
    let refOnsetSlope: Float
    let pracOnsetSlope: Float
    let onsetRatio: Float
    let refDecelQuality: Float
    let pracDecelQuality: Float
    let decelRatio: Float
    let jerkProfileSimilarity: Float
    let syntheticScore: Float
}

struct ROMInfo: Codable, Equatable {
    let refROM: Float
    let pracROM: Float
    let ratio: Float
}

struct StabilityInfo: Codable, Equatable {
    let score: Float
    let meanOffset: Float
    let pracStd: Float
}

struct ProblemSegment: Codable, Identifiable, Equatable {
    let id: String
    let startTime: TimeInterval
    let endTime: TimeInterval
    let avgDeviation: Float
    let severity: Severity

    init(
        id: String = UUID().uuidString,
        startTime: TimeInterval,
        endTime: TimeInterval,
        avgDeviation: Float,
        severity: Severity
    ) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.avgDeviation = avgDeviation
        self.severity = severity
    }

    enum Severity: String, Codable {
        case good
        case ok
        case bad

        static let goodUpperBound: Float = 20
        static let okUpperBound: Float = 38

        static func classify(_ deviation: Float) -> Severity {
            if deviation < goodUpperBound { return .good }
            if deviation < okUpperBound { return .ok }
            return .bad
        }
    }
}

struct ComparisonResult: Codable, Equatable {
    let overallScore: Float
    let danceGenre: DanceGenre
    let jointScores: [String: JointScoreInfo]
    let rhythm: RhythmAnalysis
    let powerAnalysis: [String: PowerInfo]
    let romComparison: [String: ROMInfo]
    let postureStability: [String: StabilityInfo]
    let problemSegments: [ProblemSegment]
    let alignmentPath: [AlignmentPair]
    let referenceDuration: TimeInterval
    let practiceDuration: TimeInterval
}

struct DimensionScore: Codable, Equatable {
    let name: String
    let score: Float
    let label: String
    let feedback: String
    let suggestions: [String]
}

struct EvaluationReport: Codable, Equatable {
    let dimensions: [DimensionScore]
    let overallScore: Float
    let overallSummary: String
    let criticalIssues: [String]
    let strengths: [String]
}
