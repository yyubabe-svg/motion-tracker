import Foundation

struct JointAngleSample: Codable, Equatable {
    let frameIndex: Int
    let timestamp: TimeInterval
    let value: Float
}

struct PoseSequenceQuality: Codable, Equatable {
    let validFrameRatio: Double
    let trackedJointCount: Int

    var isReliable: Bool {
        validFrameRatio >= 0.8 && trackedJointCount >= 4
    }

    var isUsable: Bool {
        isReliable || (validFrameRatio >= 0.3 && trackedJointCount >= 2)
    }
}

struct DanceSequence: Codable, Equatable {
    static let comparisonJoints = [
        "left_elbow", "right_elbow",
        "left_shoulder", "right_shoulder",
        "left_knee", "right_knee",
        "left_hip", "right_hip"
    ]

    var name: String
    var frames: [PoseResult]
    var fps: Float
    var duration: TimeInterval
    var angleHistories: [String: [JointAngleSample]]
    var postureHistories: [[String: Float]]
    var timestamps: [TimeInterval]

    init(name: String = "sequence") {
        self.name = name
        self.frames = []
        self.fps = 30
        self.duration = 0
        self.angleHistories = [:]
        self.postureHistories = []
        self.timestamps = []
    }

    init(frames: [PoseResult], fps: Float, duration: TimeInterval, name: String = "sequence") {
        self.init(name: name)
        self.frames = frames
        self.fps = fps
        self.duration = duration

        let calculator = AngleCalculator(use3D: false)
        for (index, frame) in frames.enumerated() {
            let timestamp = frame.timestamp.isFinite
                ? frame.timestamp
                : TimeInterval(index) / TimeInterval(max(fps, 1))
            addFrame(
                angles: calculator.calculateAllDanceAngles(frame),
                posture: calculator.postureMetrics(frame, useWorld: false),
                timestamp: timestamp
            )
        }
        self.frames = frames
        self.duration = max(duration, timestamps.last ?? 0)
    }

    mutating func addFrame(
        angles: [String: Float],
        posture: [String: Float] = [:],
        timestamp: TimeInterval
    ) {
        let frameIndex = timestamps.count
        timestamps.append(timestamp)
        postureHistories.append(posture)
        duration = max(duration, timestamp)

        for (joint, value) in angles {
            angleHistories[joint, default: []].append(
                JointAngleSample(
                    frameIndex: frameIndex,
                    timestamp: timestamp,
                    value: value
                )
            )
        }
    }

    func angleSequence(joint: String) -> [Float] {
        jointSamples(joint: joint).map(\.value)
    }

    func jointSamples(joint: String) -> [JointAngleSample] {
        angleHistories[joint] ?? []
    }

    var quality: PoseSequenceQuality {
        guard !timestamps.isEmpty else {
            return PoseSequenceQuality(validFrameRatio: 0, trackedJointCount: 0)
        }
        let validFrames = Set(
            angleHistories.values.flatMap { samples in
                samples.map(\.frameIndex)
            }
        )
        let trackedJointCount = Self.comparisonJoints.filter { joint in
            !(angleHistories[joint] ?? []).isEmpty
        }.count
        return PoseSequenceQuality(
            validFrameRatio: Double(validFrames.count) / Double(timestamps.count),
            trackedJointCount: trackedJointCount
        )
    }
}
