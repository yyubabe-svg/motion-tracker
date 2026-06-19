import Foundation
import CoreGraphics
import simd

/// Calculate joint angles from pose keypoints (ported from Python AngleCalculator)
struct AngleCalculator {
    let use3D: Bool

    init(use3D: Bool = true) {
        self.use3D = use3D
    }

    // MARK: - Core 3-point angle
    static func angle3Points(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Float {
        let ba = a - b; let bc = c - b
        let dot = simd_dot(ba, bc)
        let norm = simd_length(ba) * simd_length(bc) + 1e-8
        return acos(max(-1, min(1, dot / norm))) * 180 / .pi
    }

    static func angle3Points2D(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Float {
        let ba = CGPoint(x: a.x - b.x, y: a.y - b.y)
        let bc = CGPoint(x: c.x - b.x, y: c.y - b.y)
        let dot = ba.x * bc.x + ba.y * bc.y
        let norm = sqrt(ba.x*ba.x + ba.y*ba.y) * sqrt(bc.x*bc.x + bc.y*bc.y) + 1e-8
        return Float(acos(max(-1, min(1, dot / norm))) * 180 / .pi)
    }

    // MARK: - Keypoint -> simd
    private func kpCoord(_ kp: Keypoint?, useWorld: Bool = true) -> SIMD3<Float>? {
        // Vision confidence often drops during fast movement and partial blur.
        // Sequence-level quality checks still reject persistently unreliable video.
        guard let kp, kp.visibility >= 0.25 else { return nil }
        if use3D && useWorld, let wc = kp.worldCoords { return wc }
        return SIMD3<Float>(Float(kp.x), Float(kp.y), Float(kp.z))
    }

    // MARK: - Joint angles (8 joints used in DanceCoach)
    func leftElbow(_ pose: PoseResult) -> Float? {
        calculateAngle(pose, a: "left_shoulder", b: "left_elbow", c: "left_wrist")
    }
    func rightElbow(_ pose: PoseResult) -> Float? {
        calculateAngle(pose, a: "right_shoulder", b: "right_elbow", c: "right_wrist")
    }
    func leftShoulder(_ pose: PoseResult) -> Float? {
        calculateAngle(pose, a: "left_elbow", b: "left_shoulder", c: "left_hip")
    }
    func rightShoulder(_ pose: PoseResult) -> Float? {
        calculateAngle(pose, a: "right_elbow", b: "right_shoulder", c: "right_hip")
    }
    func leftKnee(_ pose: PoseResult) -> Float? {
        calculateAngle(pose, a: "left_hip", b: "left_knee", c: "left_ankle")
    }
    func rightKnee(_ pose: PoseResult) -> Float? {
        calculateAngle(pose, a: "right_hip", b: "right_knee", c: "right_ankle")
    }
    func leftHip(_ pose: PoseResult) -> Float? {
        calculateAngle(pose, a: "left_shoulder", b: "left_hip", c: "left_knee")
    }
    func rightHip(_ pose: PoseResult) -> Float? {
        calculateAngle(pose, a: "right_shoulder", b: "right_hip", c: "right_knee")
    }

    /// All 8 dance comparison joints
    var danceJoints: [(String, (PoseResult) -> Float?)] {
        [("left_elbow", leftElbow), ("right_elbow", rightElbow),
         ("left_shoulder", leftShoulder), ("right_shoulder", rightShoulder),
         ("left_knee", leftKnee), ("right_knee", rightKnee),
         ("left_hip", leftHip), ("right_hip", rightHip)]
    }

    /// Calculate all 8 joints at once
    func calculateAllDanceAngles(_ pose: PoseResult) -> [String: Float] {
        danceJoints.reduce(into: [:]) { dict, pair in
            if let v = pair.1(pose) { dict[pair.0] = v }
        }
    }

    private func calculateAngle(_ pose: PoseResult, a: String, b: String, c: String,
                                 useWorld: Bool = true) -> Float? {
        guard let ca = kpCoord(pose.keypoint(named: a), useWorld: useWorld),
              let cb = kpCoord(pose.keypoint(named: b), useWorld: useWorld),
              let cc = kpCoord(pose.keypoint(named: c), useWorld: useWorld) else { return nil }
        return Self.angle3Points(ca, cb, cc)
    }

    // MARK: - Posture Metrics (6 metrics)

    func headTilt(_ pose: PoseResult) -> Float? {
        guard let le = pose.keypoint(named: "left_ear"),
              let re = pose.keypoint(named: "right_ear") else { return nil }
        let dy = Float(abs(re.y - le.y))
        let dx = Float(abs(re.x - le.x))
        return atan2(dy, dx) * 180.0 / .pi
    }

    func neckAngle(_ pose: PoseResult, useWorld: Bool = true) -> Float? {
        guard let nose = pose.keypoint(named: "nose"),
              let ls = pose.keypoint(named: "left_shoulder"),
              let rs = pose.keypoint(named: "right_shoulder") else { return nil }
        let headPt = SIMD3<Float>(Float(nose.x), Float(nose.y), Float(nose.z))
        guard let sl = kpCoord(ls, useWorld: useWorld),
              let sr = kpCoord(rs, useWorld: useWorld) else { return nil }
        let shoulderMid = (sl + sr) / 2.0
        return atan2(abs(headPt.x - shoulderMid.x), abs(headPt.y - shoulderMid.y)) * 180.0 / .pi
    }

    func bodyLean(_ pose: PoseResult, useWorld: Bool = true) -> Float? {
        guard let ls = pose.keypoint(named: "left_shoulder"),
              let rs = pose.keypoint(named: "right_shoulder"),
              let lh = pose.keypoint(named: "left_hip"),
              let rh = pose.keypoint(named: "right_hip"),
              let sl = kpCoord(ls, useWorld: useWorld),
              let sr = kpCoord(rs, useWorld: useWorld),
              let hl = kpCoord(lh, useWorld: useWorld),
              let hr = kpCoord(rh, useWorld: useWorld) else { return nil }
        let sm = (sl + sr) / 2.0; let hm = (hl + hr) / 2.0
        return atan2(sm.x - hm.x, sm.y - hm.y) * 180.0 / .pi
    }

    func shoulderTilt(_ pose: PoseResult) -> Float? {
        guard let ls = pose.keypoint(named: "left_shoulder"),
              let rs = pose.keypoint(named: "right_shoulder") else { return nil }
        return atan2(Float(rs.y - ls.y), Float(rs.x - ls.x)) * 180.0 / .pi
    }

    func hipTilt(_ pose: PoseResult) -> Float? {
        guard let lh = pose.keypoint(named: "left_hip"),
              let rh = pose.keypoint(named: "right_hip") else { return nil }
        return atan2(Float(rh.y - lh.y), Float(rh.x - lh.x)) * 180.0 / .pi
    }

    func spineCurve(_ pose: PoseResult, useWorld: Bool = true) -> Float? {
        guard let ls = pose.keypoint(named: "left_shoulder"),
              let rs = pose.keypoint(named: "right_shoulder"),
              let lh = pose.keypoint(named: "left_hip"),
              let rh = pose.keypoint(named: "right_hip"),
              let sl = kpCoord(ls, useWorld: useWorld),
              let sr = kpCoord(rs, useWorld: useWorld),
              let hl = kpCoord(lh, useWorld: useWorld),
              let hr = kpCoord(rh, useWorld: useWorld) else { return nil }
        let sm = (sl + sr) / 2.0; let hm = (hl + hr) / 2.0
        let dy = abs(sm.y - hm.y); guard dy > 0.01 else { return nil }
        return atan2(abs(sm.x - hm.x), dy) * 180.0 / .pi
    }

    /// Posture metrics dictionary (same keys as Python)
    func postureMetrics(_ pose: PoseResult, useWorld: Bool = true) -> [String: Float] {
        var metrics: [String: Float] = [:]
        if let value = headTilt(pose) { metrics["head_tilt"] = value }
        if let value = neckAngle(pose, useWorld: useWorld) { metrics["neck_angle"] = value }
        if let value = bodyLean(pose, useWorld: useWorld) { metrics["body_lean"] = value }
        if let value = shoulderTilt(pose) { metrics["shoulder_tilt"] = value }
        if let value = hipTilt(pose) { metrics["hip_tilt"] = value }
        if let value = spineCurve(pose, useWorld: useWorld) { metrics["spine_curve"] = value }
        return metrics
    }
}
