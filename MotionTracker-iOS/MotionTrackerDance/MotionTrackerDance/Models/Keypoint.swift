import CoreGraphics
import Foundation
import simd

struct Keypoint: Codable, Equatable {
    let name: String
    let x: CGFloat
    let y: CGFloat
    let z: CGFloat
    let visibility: Float
    let presence: Float
    let worldX: Float?
    let worldY: Float?
    let worldZ: Float?

    var worldCoords: SIMD3<Float>? {
        guard let worldX, let worldY, let worldZ else { return nil }
        return SIMD3<Float>(worldX, worldY, worldZ)
    }
}
