import Foundation
import AVFoundation

struct HistoryItem: Codable, Identifiable {
    let id: UUID
    let date: Date
    let result: ComparisonResult
    let report: EvaluationReport
    let practiceVideoPath: String? // Path to local cached video if any
}

@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var items: [HistoryItem] = []
    @Published private(set) var storageBytes: Int64 = 0

    private let supportDirectory: URL
    private let maximumItemCount = 50
    private var fileURL: URL {
        supportDirectory.appendingPathComponent("history.json")
    }
    private var videosDirectory: URL {
        supportDirectory.appendingPathComponent("Videos", isDirectory: true)
    }

    static let shared = HistoryStore()

    init(supportDirectory: URL? = nil) {
        let defaultDirectory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MotionTrackerDance", isDirectory: true)
        self.supportDirectory = supportDirectory ?? defaultDirectory
        try? FileManager.default.createDirectory(
            at: self.supportDirectory,
            withIntermediateDirectories: true
        )
        load()
        cleanupOrphanedVideos()
        refreshStorageUsage()
    }

    func save(
        _ result: ComparisonResult,
        report: EvaluationReport,
        practiceVideo: AVAsset?
    ) async {
        let id = UUID()
        let videoPath = await cacheVideo(practiceVideo, id: id)
        let newItem = HistoryItem(
            id: id,
            date: Date(),
            result: result,
            report: report,
            practiceVideoPath: videoPath
        )
        items.insert(newItem, at: 0)
        if items.count > maximumItemCount {
            let expiredItems = items.dropFirst(maximumItemCount)
            expiredItems.forEach { removeCachedVideo(for: $0) }
            items = Array(items.prefix(maximumItemCount))
        }
        persist()
        cleanupOrphanedVideos()
        refreshStorageUsage()
    }

    func delete(_ item: HistoryItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        removeCachedVideo(for: items[index])
        items.remove(at: index)
        persist()
        cleanupOrphanedVideos()
        refreshStorageUsage()
    }

    func delete(at offsets: IndexSet) {
        let deletedItems = offsets.compactMap { items.indices.contains($0) ? items[$0] : nil }
        deletedItems.forEach(removeCachedVideo)
        for index in offsets.sorted(by: >) where items.indices.contains(index) {
            items.remove(at: index)
        }
        persist()
        cleanupOrphanedVideos()
        refreshStorageUsage()
    }

    func deleteAll() {
        items.forEach(removeCachedVideo)
        items.removeAll()
        persist()
        cleanupOrphanedVideos()
        refreshStorageUsage()
    }

    private func cacheVideo(_ asset: AVAsset?, id: UUID) async -> String? {
        guard let sourceURL = (asset as? AVURLAsset)?.url else { return nil }
        let videosDirectory = videosDirectory
        let destination = videosDirectory.appendingPathComponent("\(id.uuidString).mp4")

        return await Task.detached {
            do {
                try FileManager.default.createDirectory(
                    at: videosDirectory,
                    withIntermediateDirectories: true
                )
                try FileManager.default.copyItem(at: sourceURL, to: destination)
                return destination.path
            } catch {
                return nil
            }
        }.value
    }
    
    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            items = try JSONDecoder().decode([HistoryItem].self, from: data)
        } catch {
            print("HistoryStore: load failed - \(error.localizedDescription)")
        }
    }
    
    private func persist() {
        do {
            let data = try JSONEncoder().encode(items)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            print("HistoryStore: persist failed - \(error.localizedDescription)")
        }
    }

    private func removeCachedVideo(for item: HistoryItem) {
        guard let path = item.practiceVideoPath else { return }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url.deletingLastPathComponent() == videosDirectory.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func cleanupOrphanedVideos() {
        let referencedPaths = Set(items.compactMap(\.practiceVideoPath))
        guard let videoURLs = try? FileManager.default.contentsOfDirectory(
            at: videosDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        for url in videoURLs where !referencedPaths.contains(url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func refreshStorageUsage() {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: supportDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            storageBytes = 0
            return
        }
        storageBytes = enumerator.compactMap { element -> Int64? in
            guard let url = element as? URL else { return nil }
            let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            return size.map(Int64.init)
        }.reduce(0, +)
    }
}
