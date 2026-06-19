import Foundation

enum TemporaryFileStore {
    private static let prefixes = [
        "motiontracker_crop_",
        "motiontracker_normalized_",
        "motiontracker_comparison_",
        "motiontracker_clip_",
        "motiontracker_import_",
        "motiontracker_report_"
    ]

    static func makeURL(prefix: String, fileExtension: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "motiontracker_\(prefix)_\(UUID().uuidString).\(fileExtension)"
            )
    }

    static func cleanupStaleFiles(olderThan age: TimeInterval = 24 * 60 * 60) {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
        let cutoff = Date().addingTimeInterval(-age)
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        for url in urls where prefixes.contains(where: url.lastPathComponent.hasPrefix) {
            let modified = try? url.resourceValues(
                forKeys: [.contentModificationDateKey]
            ).contentModificationDate
            if modified == nil || modified! < cutoff {
                try? fileManager.removeItem(at: url)
            }
        }
    }
}
