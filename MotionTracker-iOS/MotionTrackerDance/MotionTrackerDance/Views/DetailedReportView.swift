import SwiftUI
import WebKit
import Accelerate

/// Detailed report view showing the full HTML report
struct DetailedReportView: View {
    let result: ComparisonResult
    let report: EvaluationReport
    let htmlReport: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Joint detail cards
                Text("关节详细得分").font(.title2.bold())
                ForEach(result.jointScores.keys.sorted(), id: \.self) { joint in
                    if let info = result.jointScores[joint] {
                        JointDetailCard(
                            joint: joint,
                            score: info.score,
                            deviation: info.perFrameDeviation
                        )
                    }
                }

                // Five dimension scores
                Text("五维能力评估").font(.title2.bold()).padding(.top)
                ForEach(report.dimensions.indices, id: \.self) { i in
                    DimensionDetailCard(dim: report.dimensions[i])
                }

                // Problem segments timeline
                Text("重点片段时间轴").font(.title2.bold()).padding(.top)
                TimelineSegmentsView(segments: result.problemSegments,
                                     duration: result.practiceDuration)

                // Overall summary
                Text("综合评价").font(.title2.bold()).padding(.top)
                VStack(alignment: .leading, spacing: 8) {
                    Text(report.overallSummary)
                        .font(.body)
                        .foregroundColor(.primary)
                    if !report.criticalIssues.isEmpty {
                        Text("优先提升")
                            .font(.subheadline.bold())
                            .foregroundColor(.orange)
                            .padding(.top, 4)
                        ForEach(report.criticalIssues.indices, id: \.self) { i in
                            HStack(alignment: .top) {
                                Text("•").foregroundColor(.orange)
                                Text(report.criticalIssues[i]).font(.subheadline)
                            }
                        }
                    }
                    if !report.strengths.isEmpty {
                        Text("做得好的方面")
                            .font(.subheadline.bold())
                            .foregroundColor(.green)
                            .padding(.top, 4)
                        ForEach(report.strengths.indices, id: \.self) { i in
                            HStack(alignment: .top) {
                                Text("•").foregroundColor(.green)
                                Text(report.strengths[i]).font(.subheadline)
                            }
                        }
                    }
                }
                .padding()
                .background(Color(.systemGray6))
                .cornerRadius(12)

                // Training suggestions
                Text("针对性训练建议").font(.title2.bold()).padding(.top)
                ForEach(report.dimensions.indices, id: \.self) { i in
                    let dim = report.dimensions[i]
                    if !dim.suggestions.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("[\(dim.name)]").font(.caption.bold()).foregroundColor(.blue)
                            ForEach(dim.suggestions.indices, id: \.self) { j in
                                HStack(alignment: .top) {
                                    Text("\(j+1).")
                                        .fontWeight(.bold)
                                        .foregroundColor(.blue)
                                    Text(dim.suggestions[j])
                                }
                                .font(.subheadline)
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                UpgradePromptCard(
                    title: "把报告变成每日训练",
                    subtitle: "Pro 会根据本次最低维度生成每日任务、错误复盘提醒和前后对比进步报告。",
                    trigger: "付费触发：用户读完详细报告后，最想知道下一次具体练什么。",
                    buttonTitle: "开启 AI 教练训练计划"
                )

                // WebKit HTML report
                Text("完整报告预览").font(.title2.bold()).padding(.top)
                ReportWebView(html: htmlReport)
                    .frame(height: 500)
                    .cornerRadius(12)
            }
            .padding()
        }
        .navigationTitle("详细报告")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Dimension Detail Card

struct DimensionDetailCard: View {
    let dim: DimensionScore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(dim.name)
                    .font(.headline)
                Spacer()
                Text("\(Int(dim.score)) 分")
                    .font(.title3.bold())
                    .foregroundColor(dim.score >= 80 ? .green : dim.score >= 60 ? .orange : .red)
            }
            Text(dim.feedback)
                .font(.subheadline)
                .foregroundColor(.secondary)
            if !dim.suggestions.isEmpty {
                ForEach(dim.suggestions.indices, id: \.self) { i in
                    HStack(alignment: .top, spacing: 6) {
                        Text("💡").font(.caption)
                        Text(dim.suggestions[i])
                            .font(.caption)
                            .foregroundColor(.blue)
                    }
                }
            }
            // Score bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(.systemGray5))
                        .frame(height: 6)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(dim.score >= 80 ? Color.green : dim.score >= 60 ? Color.orange : Color.red)
                        .frame(width: geo.size.width * CGFloat(dim.score) / 100, height: 6)
                }
            }
            .frame(height: 6)
        }
        .padding()
        .background(Color(.systemGray6))
        .cornerRadius(12)
    }
}

// MARK: - WKWebView wrapper for HTML

struct JointDetailCard: View {
    let joint: String
    let score: Float
    let deviation: [Float]
    private let meanDev: Float
    private let maxDev: Float

    init(joint: String, score: Float, deviation: [Float]) {
        self.joint = joint
        self.score = score
        self.deviation = deviation
        self.meanDev = deviation.isEmpty ? 0 : vDSP.mean(deviation)
        self.maxDev = deviation.max() ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(joint.replacingOccurrences(of: "_", with: " ").capitalized)
                    .font(.headline)
                Spacer()
                Text("\(Int(score))")
                    .font(.title.bold())
                    .foregroundColor(score >= 85 ? .green : score >= 70 ? .orange : .red)
            }
            Text("平均偏差: \(Int(meanDev))° | 最大偏差: \(Int(maxDev))°")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding()
        .background(Color(.systemGray6))
        .cornerRadius(12)
    }
}

// MARK: - Timeline Segments

struct TimelineSegmentsView: View {
    let segments: [ProblemSegment]
    let duration: TimeInterval

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Timeline bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(.systemGray4))
                        .frame(height: 20)

                    ForEach(segments) { seg in
                        let x = seg.startTime / duration * geo.size.width
                        let w = (seg.endTime - seg.startTime) / duration * geo.size.width
                        RoundedRectangle(cornerRadius: 4)
                            .fill(seg.severity == .bad ? Color.red :
                                  seg.severity == .ok ? Color.orange : Color.green)
                            .frame(width: max(w, 4), height: 16)
                            .position(x: x + max(w, 4)/2, y: 10)
                    }
                }
            }
            .frame(height: 24)

            // Legend
            HStack(spacing: 16) {
                legendDot(color: .green, label: "偏差 <20°")
                legendDot(color: .orange, label: "20-38°")
                legendDot(color: .red, label: ">38°")
            }
            .font(.caption)
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
        }
    }
}

// MARK: - WKWebView wrapper for HTML

struct ReportWebView: UIViewRepresentable {
    let html: String

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.scrollView.isScrollEnabled = true
        webView.loadHTMLString(html, baseURL: nil)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        webView.loadHTMLString(html, baseURL: nil)
    }
}
