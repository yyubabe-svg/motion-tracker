import Foundation
import Vision
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo

/// Vision Framework-based pose detection (19 keypoints → mapped to our system)
/// Uses VNDetectHumanBodyPoseRequest with a Simulator-safe compute preference.
final class PoseDetectionService {
    private let poseRequest = PoseDetectionService.makeBodyPoseRequest()
    private let sequenceHandler = VNSequenceRequestHandler()

    static func makeBodyPoseRequest() -> VNDetectHumanBodyPoseRequest {
        let request = VNDetectHumanBodyPoseRequest()
#if targetEnvironment(simulator)
        // Prefer CPU on Simulator. If the runtime omits the Vision model itself,
        // the throwing detection path reports that limitation to the user.
        request.usesCPUOnly = true
#endif
        return request
    }

    // MARK: - 19→33 Keypoint Mapping
    /// Maps Vision keypoints to our standard naming (bridge for DanceCoach 8 joints)
    static let visionToStandard: [VNHumanBodyPoseObservation.JointName: String] = [
        .nose: "nose",
        .leftEye: "left_eye", .rightEye: "right_eye",
        .leftEar: "left_ear", .rightEar: "right_ear",
        .leftShoulder: "left_shoulder", .rightShoulder: "right_shoulder",
        .leftElbow: "left_elbow", .rightElbow: "right_elbow",
        .leftWrist: "left_wrist", .rightWrist: "right_wrist",
        .leftHip: "left_hip", .rightHip: "right_hip",
        .leftKnee: "left_knee", .rightKnee: "right_knee",
        .leftAnkle: "left_ankle", .rightAnkle: "right_ankle"
    ]

    // MARK: - Single frame detection

    func detectPose(from sampleBuffer: CMSampleBuffer) -> PoseResult? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let timestamp = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))

        do {
            try sequenceHandler.perform([poseRequest], on: pixelBuffer)
            guard let observation = poseRequest.results?.first as? VNHumanBodyPoseObservation
            else { return nil }

            return observationToResult(observation, width: CVPixelBufferGetWidth(pixelBuffer),
                                       height: CVPixelBufferGetHeight(pixelBuffer), timestamp: timestamp)
        } catch {
            print("Pose detection error: \(error)")
            return nil
        }
    }

    func detectPose(from ciImage: CIImage) -> PoseResult? {
        do {
            return try detectPoseThrowing(from: ciImage)
        } catch {
            print("Pose detection error: \(error.localizedDescription)")
            return nil
        }
    }

    func detectPoseThrowing(from ciImage: CIImage) throws -> PoseResult? {
        let request = Self.makeBodyPoseRequest()
        let handler = VNImageRequestHandler(ciImage: ciImage, options: [:])
        try handler.perform([request])
        guard let observation = request.results?.first else { return nil }
        return observationToResult(
            observation,
            width: Int(ciImage.extent.width),
            height: Int(ciImage.extent.height),
            timestamp: 0
        )
    }

    // MARK: - Multi-person detection (for Select Person Step)

    /// Detects all persons in an image using `VNDetectHumanRectanglesRequest` (Revision 2).
    /// - Returns: Array of (observation, index) tuples. Observations are `VNHumanObservation`
    ///   objects providing bounding boxes for each detected person.
    /// - Note: `VNDetectHumanBodyPoseRequest` only detects the single most prominent person,
    ///   so we use human-rectangle detection as the primary multi-person strategy.
    func detectAllPersons(from ciImage: CIImage) -> [(Any, Int)] {
        // Primary: multi-person rectangle detection (Revision 2 — iOS 16+)
        let rectRequest = VNDetectHumanRectanglesRequest()
        rectRequest.revision = VNDetectHumanRectanglesRequestRevision2
        rectRequest.upperBodyOnly = false
#if targetEnvironment(simulator)
        rectRequest.usesCPUOnly = true
#endif

        let handler = VNImageRequestHandler(ciImage: ciImage, options: [:])
        do {
            try handler.perform([rectRequest])
        } catch {
            print("detectAllPersons: rectangle detection failed - \(error.localizedDescription)")
            return fallbackSinglePerson(from: ciImage)
        }

        guard let rectObservations = rectRequest.results, !rectObservations.isEmpty else {
            print("detectAllPersons: no rectangles found, falling back to single-person pose")
            return fallbackSinglePerson(from: ciImage)
        }

        // Filter: confidence > 0.3, minimum size 5% width × 10% height
        let minWidth: CGFloat = 0.05
        let minHeight: CGFloat = 0.10
        let validObservations = rectObservations.filter { obs in
            obs.boundingBox.width >= minWidth &&
            obs.boundingBox.height >= minHeight &&
            obs.confidence > 0.3
        }

        if validObservations.isEmpty {
            print("detectAllPersons: all rectangles filtered out, falling back")
            return fallbackSinglePerson(from: ciImage)
        }

        // Sort by confidence descending, then by size (larger = more likely a full person)
        let sorted = validObservations.sorted { a, b in
            let aScore = a.confidence * Float(a.boundingBox.width * a.boundingBox.height)
            let bScore = b.confidence * Float(b.boundingBox.width * b.boundingBox.height)
            return aScore > bScore
        }

        print("detectAllPersons: detected \(sorted.count) person(s)")
        return sorted.enumerated().map { ($0.element, $0.offset) }
    }

    /// Fallback: single-person pose detection when rectangle detection finds nothing.
    private func fallbackSinglePerson(from ciImage: CIImage) -> [(Any, Int)] {
        let poseRequest = Self.makeBodyPoseRequest()
        let handler = VNImageRequestHandler(ciImage: ciImage, options: [:])
        do {
            try handler.perform([poseRequest])
            guard let observation = poseRequest.results?.first else { return [] }
            print("detectAllPersons: fallback pose found 1 person")
            return [(observation, 0)]
        } catch {
            print("detectAllPersons: fallback failed - \(error.localizedDescription)")
            return []
        }
    }

    // MARK: - Bounding box from observation (兼容两种检测输入)

    static func boundingBox(for observation: Any) -> CGRect? {
        if let obs = observation as? VNHumanBodyPoseObservation {
            // 通过计算所有关键点的外接矩形获取 bbox
            var minX: Float = 1, minY: Float = 1, maxX: Float = 0, maxY: Float = 0
            var found = false
            for jointName in VNHumanBodyPoseObservation.JointName.allCases {
                if let point = try? obs.recognizedPoint(jointName), point.confidence > 0.1 {
                    minX = min(minX, Float(point.location.x))
                    minY = min(minY, Float(point.location.y))
                    maxX = max(maxX, Float(point.location.x))
                    maxY = max(maxY, Float(point.location.y))
                    found = true
                }
            }
            guard found else { return nil }
            
            // 姿态检测到的框通常比较紧凑，加一点 padding
            let padding: Float = 0.05
            let w = maxX - minX, h = maxY - minY; guard w > 0.01, h > 0.01 else { return nil }
            
            return CGRect(
                x: CGFloat(max(0, minX - w * padding)),
                y: CGFloat(max(0, minY - h * padding)),
                width: CGFloat(min(1, w * (1 + 2 * padding))),
                height: CGFloat(min(1, h * (1 + 2 * padding))))
        } else if let obs = observation as? VNDetectedObjectObservation {
            return obs.boundingBox
        }
        return nil
    }

    // MARK: - Helpers

    private func observationToResult(_ observation: VNHumanBodyPoseObservation,
                                      width: Int, height: Int, timestamp: TimeInterval) -> PoseResult {
        let keypoints = Self.extractKeypoints(from: observation)
        return PoseResult(keypoints: keypoints, timestamp: timestamp,
                          confidence: Float(observation.confidence),
                          imageWidth: width, imageHeight: height)
    }

    static func extractKeypoints(from observation: VNHumanBodyPoseObservation) -> [Keypoint] {
        var keypoints: [Keypoint] = []
        for (visionKey, standardName) in visionToStandard {
            if let point = try? observation.recognizedPoint(visionKey), point.confidence > 0.1 {
                keypoints.append(Keypoint(
                    name: standardName,
                    x: CGFloat(point.location.x),
                    y: CGFloat(point.location.y),
                    z: 0,
                    visibility: Float(point.confidence),
                    presence: Float(point.confidence),
                    worldX: nil, worldY: nil, worldZ: nil
                ))
            }
        }
        return keypoints
    }
    
}

extension VNHumanBodyPoseObservation.JointName: @retroactive CaseIterable {
    public static var allCases: [VNHumanBodyPoseObservation.JointName] {
        [.nose, .leftEye, .rightEye, .leftEar, .rightEar,
         .leftShoulder, .rightShoulder, .leftElbow, .rightElbow,
         .leftWrist, .rightWrist, .leftHip, .rightHip,
         .leftKnee, .rightKnee, .leftAnkle, .rightAnkle,
         .neck, .root]
    }
}
