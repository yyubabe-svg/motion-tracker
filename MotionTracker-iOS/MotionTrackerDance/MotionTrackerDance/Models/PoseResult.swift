import Foundation

struct PoseResult: Codable, Equatable {
    var keypoints: [Keypoint]
    var timestamp: TimeInterval
    var confidence: Float
    var imageWidth: Int
    var imageHeight: Int

    func keypoint(named name: String) -> Keypoint? {
        keypoints.first { $0.name == name }
    }
}
