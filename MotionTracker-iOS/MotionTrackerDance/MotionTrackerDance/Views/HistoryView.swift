import SwiftUI
import AVFoundation

struct HistoryView: View {
    @StateObject private var store = HistoryStore.shared
    @State private var showsDeleteAllConfirmation = false
    
    var body: some View {
        NavigationStack {
            Group {
                if store.items.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "clock.badge.questionmark")
                            .font(.system(size: 48))
                            .foregroundColor(.secondary)
                        Text("暂无对比记录")
                            .font(.headline)
                        Text("完成舞蹈对比后，记录将显示在这里")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                } else {
                    List {
                        Section {
                            HStack {
                                Label("\(store.items.count) 条记录", systemImage: "archivebox")
                                Spacer()
                                Text(ByteCountFormatter.string(
                                    fromByteCount: store.storageBytes,
                                    countStyle: .file
                                ))
                                .foregroundColor(.secondary)
                            }
                            .font(.subheadline)
                        }

                        Section("对比记录") {
                            ForEach(store.items) { item in
                                historyRow(item)
                            }
                            .onDelete(perform: store.delete)
                        }
                    }
                }
            }
            .navigationTitle("记录")
            .toolbar {
                if !store.items.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        EditButton()
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清空", role: .destructive) {
                            showsDeleteAllConfirmation = true
                        }
                    }
                }
            }
            .confirmationDialog(
                "清空全部历史记录？",
                isPresented: $showsDeleteAllConfirmation,
                titleVisibility: .visible
            ) {
                Button("清空记录和缓存视频", role: .destructive) {
                    store.deleteAll()
                }
            } message: {
                Text("评估报告和历史视频都会从本机删除，此操作无法撤销。")
            }
        }
    }

    private func historyRow(_ item: HistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink(destination: DetailedReportView(
                result: item.result,
                report: item.report,
                htmlReport: HTMLReportGenerator.generate(
                    result: item.result,
                    report: item.report
                )
            )) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.result.danceGenre.displayName)
                        .font(.headline)
                    HStack {
                        Text("得分: \(Int(item.report.overallScore))")
                            .foregroundColor(item.report.overallScore > 80 ? .green : .orange)
                        Spacer()
                        Text(item.date, style: .date)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            if let path = item.practiceVideoPath,
               FileManager.default.fileExists(atPath: path) {
                NavigationLink {
                    VideoPlayerView(asset: AVAsset(url: URL(fileURLWithPath: path)))
                } label: {
                    Label("查看练习视频", systemImage: "play.rectangle")
                        .font(.caption)
                }
            }
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                store.delete(item)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
}
