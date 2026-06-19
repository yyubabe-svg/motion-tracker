import CoreGraphics
import Foundation

extension CGRect {
    var isNaN: Bool {
        origin.x.isNaN || origin.y.isNaN || size.width.isNaN || size.height.isNaN
    }
}

func iou(_ a: CGRect, _ b: CGRect) -> Float {
    let intersection = a.intersection(b)
    if intersection.isEmpty { return 0 }
    let intersectionArea = Float(intersection.width * intersection.height)
    let unionArea = Float(a.width * a.height + b.width * b.height) - intersectionArea
    return unionArea > 0 ? intersectionArea / unionArea : 0
}

func bestMatchingBox(
    previous: CGRect,
    candidates: [CGRect],
    minimumIoU: Float
) -> CGRect? {
    candidates
        .map { ($0, iou(previous, $0)) }
        .filter { $0.1 >= minimumIoU }
        .max { $0.1 < $1.1 }?
        .0
}

func applyTransform(to size: CGSize, with transform: CGAffineTransform) -> CGSize {
    let transformedRect = CGRect(origin: .zero, size: size).applying(transform)
    return CGSize(
        width: abs(transformedRect.width),
        height: abs(transformedRect.height)
    )
}

enum ProcessingError: Error, LocalizedError {
    case noVideoTrack
    case exportFailed
    case compositionFailed
    case personNotFound
    case saveFailed
    case multiplePeopleDetected(String)
    case insufficientPoseData(String, Int, Int)
    case poseDetectionFailed(String, String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "所选文件不包含视频轨道"
        case .exportFailed: return "视频导出失败，请稍后重试"
        case .compositionFailed: return "无法创建视频合成任务"
        case .personNotFound: return "没有找到所选人物"
        case .saveFailed: return "无法保存到相册，请检查照片权限和存储空间"
        case .multiplePeopleDetected(let label):
            return "\(label)检测到多个人物，请先在“单人剪辑”中导出目标人物后再进行对比"
        case .insufficientPoseData(let label, let percent, let joints):
            return "\(label)有效姿态仅占 \(percent)%、稳定关节 \(joints) 个，无法可靠评分。请确认人物全身清晰可见且没有严重遮挡"
        case .poseDetectionFailed(let label, let detail):
#if targetEnvironment(simulator)
            return "\(label)人体姿态模型无法在当前 Simulator 运行。该运行时缺少 Apple Vision 模型资源，请改用真机验证舞蹈评分。详情：\(detail)"
#else
            return "\(label)人体姿态模型运行失败：\(detail)"
#endif
        }
    }
}
