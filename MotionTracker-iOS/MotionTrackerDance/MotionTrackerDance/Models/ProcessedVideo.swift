import AVFoundation
import CoreGraphics
import Foundation

struct DetectedPerson: Identifiable, Equatable {
    let id: Int
    let boundingBox: CGRect
    let confidence: Float
    let averageBBox: CGRect
}

struct ProcessedVideo: Identifiable {
    let id: UUID
    let asset: AVAsset
    let outputURL: URL
    let duration: TimeInterval
    let size: CGSize

    init(
        id: UUID = UUID(),
        asset: AVAsset,
        outputURL: URL,
        duration: TimeInterval,
        size: CGSize
    ) {
        self.id = id
        self.asset = asset
        self.outputURL = outputURL
        self.duration = duration
        self.size = size
    }
}
