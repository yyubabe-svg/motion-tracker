import AVFoundation
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum VideoImportError: LocalizedError, Equatable {
    case missingVideo
    case invalidDuration
    case tooLong(maximumMinutes: Int)
    case tooLarge(maximumMegabytes: Int)
    case unavailable

    var errorDescription: String? {
        switch self {
        case .missingVideo: return "所选文件不包含可播放的视频轨道"
        case .invalidDuration: return "无法读取视频时长，请尝试其他视频"
        case .tooLong(let minutes): return "视频最长支持 \(minutes) 分钟"
        case .tooLarge(let megabytes): return "视频文件不能超过 \(megabytes) MB"
        case .unavailable: return "无法读取所选视频，请确认视频已从 iCloud 下载"
        }
    }
}

enum VideoImportPolicy {
    static let maximumDuration: TimeInterval = 5 * 60
    static let maximumFileSize: Int64 = 1024 * 1024 * 1024

    static func validate(duration: TimeInterval, fileSize: Int64?, hasVideoTrack: Bool) throws {
        guard hasVideoTrack else { throw VideoImportError.missingVideo }
        guard duration.isFinite, duration > 0 else { throw VideoImportError.invalidDuration }
        guard duration <= maximumDuration else {
            throw VideoImportError.tooLong(maximumMinutes: Int(maximumDuration / 60))
        }
        if let fileSize, fileSize > maximumFileSize {
            throw VideoImportError.tooLarge(
                maximumMegabytes: Int(maximumFileSize / 1024 / 1024)
            )
        }
    }
}

struct VideoPicker: UIViewControllerRepresentable {
    @Binding var asset: AVAsset?
    let didPick: () -> Void
    let didFail: (String) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .videos
        config.selectionLimit = 1
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let parent: VideoPicker

        init(_ parent: VideoPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let result = results.first else { return }

            if let assetID = result.assetIdentifier,
               let photoAsset = PHAsset.fetchAssets(
                   withLocalIdentifiers: [assetID],
                   options: nil
               ).firstObject {
                let options = PHVideoRequestOptions()
                options.deliveryMode = .highQualityFormat
                options.isNetworkAccessAllowed = true
                PHImageManager.default().requestAVAsset(
                    forVideo: photoAsset,
                    options: options
                ) { [weak self] asset, _, _ in
                    guard let self else { return }
                    if let asset {
                        self.validateAndFinish(asset)
                    } else {
                        self.loadFileRepresentation(result)
                    }
                }
                return
            }
            loadFileRepresentation(result)
        }

        private func loadFileRepresentation(_ result: PHPickerResult) {
            result.itemProvider.loadFileRepresentation(
                forTypeIdentifier: UTType.movie.identifier
            ) { [weak self] url, error in
                guard let self else { return }
                guard error == nil, let url else {
                    self.fail(VideoImportError.unavailable)
                    return
                }

                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let targetURL = TemporaryFileStore.makeURL(
                    prefix: "import",
                    fileExtension: url.pathExtension.isEmpty ? "mov" : url.pathExtension
                )
                do {
                    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                    let fileSize = attributes[.size] as? Int64
                    if let fileSize, fileSize > VideoImportPolicy.maximumFileSize {
                        throw VideoImportError.tooLarge(
                            maximumMegabytes: Int(VideoImportPolicy.maximumFileSize / 1024 / 1024)
                        )
                    }
                    try FileManager.default.copyItem(at: url, to: targetURL)
                    validateAndFinish(AVAsset(url: targetURL), removeOnFailure: targetURL)
                } catch {
                    try? FileManager.default.removeItem(at: targetURL)
                    fail(error)
                }
            }
        }

        private func validateAndFinish(
            _ selectedAsset: AVAsset,
            removeOnFailure temporaryURL: URL? = nil
        ) {
            Task {
                do {
                    let duration = try await selectedAsset.load(.duration).seconds
                    let hasVideoTrack = try await selectedAsset.load(.tracks)
                        .contains(where: { $0.mediaType == .video })
                    let fileSize: Int64? = (selectedAsset as? AVURLAsset).flatMap {
                        (try? FileManager.default.attributesOfItem(atPath: $0.url.path)[.size]) as? Int64
                    }
                    try VideoImportPolicy.validate(
                        duration: duration,
                        fileSize: fileSize,
                        hasVideoTrack: hasVideoTrack
                    )
                    await MainActor.run {
                        self.parent.asset = selectedAsset
                        self.parent.didPick()
                    }
                } catch {
                    if let temporaryURL {
                        try? FileManager.default.removeItem(at: temporaryURL)
                    }
                    fail(error)
                }
            }
        }

        private func fail(_ error: Error) {
            DispatchQueue.main.async {
                self.parent.didFail(error.localizedDescription)
            }
        }
    }
}
