import SwiftUI

/// Root tab view for single-person clipping, comparison, and history.
struct ContentView: View {
    @State private var selectedTab: Tab = .clip

    enum Tab: Hashable { case clip, compare, history }

    var body: some View {
        TabView(selection: $selectedTab) {
            SinglePersonClipView()
                .tabItem {
                    Label("单人剪辑", systemImage: "person.crop.rectangle")
                }
                .tag(Tab.clip)

            DanceCompareView()
                .tabItem {
                    Label("舞蹈对比", systemImage: "figure.dance")
                }
                .tag(Tab.compare)

            HistoryView()
                .tabItem {
                    Label("记录", systemImage: "clock")
                }
                .tag(Tab.history)
        }
        .tint(.blue)
    }
}

// MARK: - Interactive Timeline (shared between ContentView and DetailedReportView)

struct InteractiveTimelineView: View {
    let segments: [ProblemSegment]
    let duration: TimeInterval
    let onTap: (ProblemSegment) -> Void
    @State private var selectedId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(.systemGray5))
                        .frame(height: 24)
                    ForEach(segments) { seg in
                        let x = seg.startTime / duration * geo.size.width
                        let w = max(6, (seg.endTime - seg.startTime) / duration * geo.size.width)
                        let isSelected = selectedId == seg.id
                        RoundedRectangle(cornerRadius: 3)
                            .fill(seg.severity == .bad ? Color.red :
                                  seg.severity == .ok ? Color.orange : Color.green)
                            .frame(width: w, height: isSelected ? 20 : 16)
                            .overlay(isSelected ?
                                RoundedRectangle(cornerRadius: 3).stroke(Color.primary, lineWidth: 1.5) : nil)
                            .position(x: x + w / 2, y: 12)
                            .onTapGesture {
                                selectedId = seg.id
                                onTap(seg)
                            }
                    }
                }
            }
            .frame(height: 28)

            HStack(spacing: 14) {
                legendDot(.green, "<20°")
                legendDot(.orange, "20–38°")
                legendDot(.red, ">38°")
            }
            .font(.caption2)
        }
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).foregroundColor(.secondary)
        }
    }
}
