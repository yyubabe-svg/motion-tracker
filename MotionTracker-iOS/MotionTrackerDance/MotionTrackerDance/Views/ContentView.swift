import SwiftUI

/// Root tab view for single-person clipping, comparison, and history.
struct ContentView: View {
    @State private var selectedTab: Tab = .clip

    enum Tab: Hashable { case clip, compare, history, membership }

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

            MembershipView()
                .tabItem {
                    Label("会员", systemImage: "crown")
                }
                .tag(Tab.membership)
        }
        .tint(.blue)
    }
}

// MARK: - Membership and paywall

enum MembershipPlan: String, CaseIterable, Identifiable {
    case free
    case pro
    case proPlus

    var id: String { rawValue }

    var title: String {
        switch self {
        case .free: return "Free"
        case .pro: return "Pro"
        case .proPlus: return "Pro+"
        }
    }

    var price: String {
        switch self {
        case .free: return "0元"
        case .pro: return "58元/月"
        case .proPlus: return "98元/月"
        }
    }

    var headline: String {
        switch self {
        case .free: return "体验 AI 舞蹈分析"
        case .pro: return "每天被 AI 教练带着练"
        case .proPlus: return "为高频练习和作品发布准备"
        }
    }

    var useCase: String {
        switch self {
        case .free: return "适合初次体验、偶尔上传视频看分数。"
        case .pro: return "适合持续练舞、想看完整报告和进步趋势的用户。"
        case .proPlus: return "适合舞蹈博主、比赛用户和高频训练用户。"
        }
    }

    var features: [String] {
        switch self {
        case .free:
            return [
                "每日 1 次 AI 分析",
                "基础评分和 3 条关键问题",
                "最近 3 次训练记录",
                "普通分享卡片，带 Motion Tracker 标识"
            ]
        case .pro:
            return [
                "每日多次 AI 分析",
                "完整动作拆解和训练任务",
                "前后对比、无限历史和进步趋势",
                "高清分享卡片和 AI 教练点评"
            ]
        case .proPlus:
            return [
                "逐秒动作诊断和身体部位细分",
                "周报/月报和专属 AI 教练语气",
                "高级对比视频导出和无水印分享",
                "挑战赛高级排名和新功能优先体验"
            ]
        }
    }

    var accentColor: Color {
        switch self {
        case .free: return .gray
        case .pro: return .blue
        case .proPlus: return .purple
        }
    }
}

struct MembershipView: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("AI 舞蹈教练 Pro", systemImage: "sparkles")
                            .font(.title2.bold())
                        Text("免费版让用户确认 AI 看得准；Pro 负责把用户带进每天练、看到进步、愿意分享的成长循环。")
                            .foregroundColor(.secondary)
                            .lineSpacing(3)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        LinearGradient(
                            colors: [Color.blue.opacity(0.16), Color.purple.opacity(0.12)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .cornerRadius(16)

                    UpgradePromptCard(
                        title: "你已经看到问题了",
                        subtitle: "解锁完整报告，知道具体哪几个动作拖慢了分数。",
                        trigger: "最佳触发：第一次分析后、第二次想看进步对比、连续训练 3 天、点击历史趋势或高清分享时。",
                        buttonTitle: "解锁 Pro 训练计划"
                    )

                    Text("套餐边界")
                        .font(.title3.bold())

                    ForEach(MembershipPlan.allCases) { plan in
                        MembershipPlanCard(plan: plan)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("免费够用但想付费的设计")
                            .font(.headline)
                        PaywallRuleRow(title: "免费给结果", detail: "展示总分、最大问题、基础建议，让用户相信 AI 有用。")
                        PaywallRuleRow(title: "付费给路径", detail: "完整错误拆解、每日任务、前后对比和进步趋势只在 Pro 解锁。")
                        PaywallRuleRow(title: "在进步时收费", detail: "用户看到 +6 分或连续训练后，付费理由从买功能变成继续变强。")
                    }
                    .padding()
                    .background(Color(.systemGray6))
                    .cornerRadius(14)
                }
                .padding()
            }
            .navigationTitle("会员")
        }
    }
}

struct MembershipPlanCard: View {
    let plan: MembershipPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.title)
                        .font(.title3.bold())
                    Text(plan.headline)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text(plan.price)
                    .font(.headline.bold())
                    .foregroundColor(plan.accentColor)
            }

            Text(plan.useCase)
                .font(.caption)
                .foregroundColor(.secondary)

            ForEach(plan.features, id: \.self) { feature in
                Label(feature, systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundColor(.primary)
            }
        }
        .padding()
        .background(plan.accentColor.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(plan.accentColor.opacity(0.28), lineWidth: 1)
        )
        .cornerRadius(14)
    }
}

struct UpgradePromptCard: View {
    let title: String
    let subtitle: String
    let trigger: String
    let buttonTitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: "lock.open.fill")
                .font(.headline)
            Text(subtitle)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .lineSpacing(3)
            Text(trigger)
                .font(.caption)
                .foregroundColor(.blue)
            Button {
                // StoreKit can be wired here; the card already carries the paywall context.
            } label: {
                Text(buttonTitle)
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(10)
            }
        }
        .padding()
        .background(Color.blue.opacity(0.08))
        .cornerRadius(14)
    }
}

struct PaywallRuleRow: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.subheadline.bold())
            Text(detail)
                .font(.caption)
                .foregroundColor(.secondary)
        }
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
