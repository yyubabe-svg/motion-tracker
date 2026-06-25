import SwiftUI

/// Dance comparison feature.
/// Flow: pick practice video → pick reference video → process → results.
struct DanceCompareView: View {
    @StateObject private var vm = DanceCompareViewModel()
    @State private var showPracticePicker = false
    @State private var showRefPicker = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    switch vm.currentStep {
                    case .selectPractice:
                        practiceStep
                    case .selectReference:
                        referenceStep
                    case .processing:
                        processingStep
                    case .results:
                        resultsStep
                    }
                }
                .padding()
            }
            .navigationTitle("舞蹈对比")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                if vm.currentStep != .selectPractice {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("取消") { vm.reset() }
                    }
                }
            }
            .sheet(isPresented: $showPracticePicker) {
                VideoPicker(
                    asset: $vm.practiceVideo,
                    didPick: { vm.currentStep = .selectReference },
                    didFail: { vm.errorMessage = $0 }
                )
            }
            .sheet(isPresented: $showRefPicker) {
                VideoPicker(
                    asset: $vm.referenceVideo,
                    didPick: { vm.startComparison() },
                    didFail: { vm.errorMessage = $0 }
                )
            }
            .sheet(isPresented: $vm.showSegmentDetail) {
                if let seg = vm.selectedSegment, let result = vm.comparisonResult {
                    segmentDetailSheet(seg, result)
                }
            }
            .alert(
                "提示",
                isPresented: Binding(
                    get: { vm.errorMessage != nil },
                    set: { if !$0 { vm.errorMessage = nil } }
                )
            ) {
                Button("确定") { vm.errorMessage = nil }
            } message: {
                Text(vm.errorMessage ?? "")
            }
        }
    }

    // MARK: - Step 1: Practice video

    private var practiceStep: some View {
        VStack(spacing: 24) {
            Spacer().frame(height: 40)

            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.orange.opacity(0.12))
                        .frame(width: 80, height: 80)
                    Image(systemName: "figure.dance")
                        .font(.system(size: 36))
                        .foregroundColor(.orange)
                }
                Text("上传你的练习视频")
                    .font(.title3.bold())
                Text("请上传单人全身练习视频，系统会自动标准化并分析姿态")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button {
                showPracticePicker = true
            } label: {
                Label("选择练习视频", systemImage: "video.badge.plus")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.orange)
                    .foregroundColor(.white)
                    .cornerRadius(14)
            }
        }
    }

    // MARK: - Step 2: Reference video

    private var referenceStep: some View {
        VStack(spacing: 24) {
            Spacer().frame(height: 20)

            // Practice video card (selected)
            VStack(spacing: 6) {
                HStack {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                    Text("练习视频已选择").font(.subheadline.bold()).foregroundColor(.green)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Color.green.opacity(0.1))
                .cornerRadius(20)
                Text("接下来选择参考示范视频")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }

            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.blue.opacity(0.12))
                        .frame(width: 80, height: 80)
                    Image(systemName: "star.fill")
                        .font(.system(size: 36))
                        .foregroundColor(.blue)
                }
                Text("上传参考示范视频")
                    .font(.title3.bold())
                Text("请上传单人全身示范视频；多人视频请先使用单人剪辑")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }

            Picker("舞种", selection: $vm.selectedGenre) {
                ForEach(DanceGenre.allCases, id: \.self) { genre in
                    Text(genre.displayName).tag(genre)
                }
            }
            .pickerStyle(.segmented)

            Button {
                showRefPicker = true
            } label: {
                Label("选择参考视频并开始比对", systemImage: "arrow.triangle.merge")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(14)
            }
        }
    }

    // MARK: - Processing

    private var processingStep: some View {
        VStack(spacing: 24) {
            Spacer().frame(height: 60)
            ProgressView()
                .scaleEffect(1.8)
                .padding(.bottom, 8)
            ProgressView(value: vm.progress)
                .padding(.horizontal, 24)
            Text("\(Int(vm.progress * 100))%")
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
            Text(vm.progressMessage)
                .font(.headline)
                .foregroundColor(.secondary)
            Button("取消处理", role: .cancel) {
                vm.cancelComparison()
            }
            Spacer()
        }
    }

    // MARK: - Results

    @ViewBuilder
    private var resultsStep: some View {
        if let result = vm.comparisonResult, let report = vm.evaluationReport {
            VStack(spacing: 16) {
                resultsContent(result, report)
            }
        } else {
            Text("无结果数据").foregroundColor(.secondary).padding(.vertical, 60)
        }
    }

    private func resultsContent(_ result: ComparisonResult, _ report: EvaluationReport) -> some View {
        Group {
            if let warning = vm.resultWarningMessage {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundColor(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(Color.orange.opacity(0.08))
                    .cornerRadius(12)
            }

            // ── Hero Score ──
            VStack(spacing: 6) {
                let color = report.overallScore >= 75 ? Color.green : report.overallScore >= 55 ? Color.orange : Color.red
                ZStack {
                    Circle()
                        .stroke(color.opacity(0.2), lineWidth: 10)
                        .frame(width: 120, height: 120)
                    VStack(spacing: 0) {
                        Text("\(Int(report.overallScore))")
                            .font(.system(size: 40, weight: .bold))
                            .foregroundColor(color)
                        Text(report.overallScore >= 88 ? "优秀" : report.overallScore >= 75 ? "良好" : report.overallScore >= 55 ? "有潜力" : "继续打磨")
                            .font(.caption)
                            .foregroundColor(color)
                    }
                }
                Text("综合得分")
                    .font(.headline)
            }
            .padding(.vertical, 8)

            // ── Summary ──
            VStack(alignment: .leading, spacing: 8) {
                Label("综合评价", systemImage: "text.alignleft")
                    .font(.subheadline.bold())
                    .foregroundColor(.primary)
                Text(report.overallSummary)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineSpacing(3)
            }
            .padding()
            .background(Color(.systemGray6))
            .cornerRadius(12)

            UpgradePromptCard(
                title: "解锁完整动作拆解",
                subtitle: "免费版先告诉你总分和最大问题；Pro 会把低分动作、重点片段、今日训练任务和前后进步路径串起来。",
                trigger: paywallTriggerText(result, report),
                buttonTitle: "升级 Pro，看完整变强路径"
            )

            // ── Dimension bars ──
            VStack(alignment: .leading, spacing: 8) {
                Label("五维评估", systemImage: "chart.bar.fill")
                    .font(.subheadline.bold())
                ForEach(report.dimensions, id: \.name) { dim in
                    dimensionRow(dim)
                }
            }
            .padding()
            .background(Color(.systemGray6))
            .cornerRadius(12)

            // ── Problem segments ──
            if !result.problemSegments.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("重点片段", systemImage: "scope")
                        .font(.subheadline.bold())
                    InteractiveTimelineView(
                        segments: result.problemSegments,
                        duration: result.practiceDuration,
                        onTap: { vm.selectSegment($0) })
                }
                .padding()
                .background(Color(.systemGray6))
                .cornerRadius(12)
            }

            // ── Actions ──
            VStack(spacing: 10) {
                if let htmlURL = vm.htmlReportURL {
                    ShareLink(item: htmlURL, subject: Text("舞蹈比对报告"),
                              message: Text("Motion Tracker 舞蹈比对结果")) {
                        Label("分享 HTML 报告", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .cornerRadius(12)
                    }
                }

                if vm.sideBySideVideo != nil {
                    NavigationLink {
                        VideoPlayerView(asset: vm.sideBySideVideo)
                    } label: {
                        Label("查看对比视频", systemImage: "play.rectangle")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color(.systemGray5))
                            .foregroundColor(.primary)
                            .cornerRadius(12)
                    }
                }

                NavigationLink {
                    DetailedReportView(result: result,
                                       report: report,
                                       htmlReport: vm.htmlReport ?? "")
                } label: {
                    Label("查看详细报告", systemImage: "doc.text.magnifyingglass")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color(.systemGray5))
                        .foregroundColor(.primary)
                        .cornerRadius(12)
                }

                Button {
                    vm.reset()
                } label: {
                    Label("重新对比", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color(.systemGray5))
                        .foregroundColor(.primary)
                        .cornerRadius(12)
                }
            }

            // ── Priority improvements ──
            if !report.criticalIssues.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("优先提升", systemImage: "arrow.up.forward.circle")
                        .font(.subheadline.bold())
                        .foregroundColor(.orange)
                    ForEach(report.criticalIssues.indices, id: \.self) { i in
                        Label(report.criticalIssues[i], systemImage: "circle.fill")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
                .padding()
                .background(Color.orange.opacity(0.06))
                .cornerRadius(12)
            }
        }
    }

    private func paywallTriggerText(_ result: ComparisonResult, _ report: EvaluationReport) -> String {
        if let segment = result.problemSegments.first {
            return "付费触发：第 \(String(format: "%.1f", segment.startTime))s-\(String(format: "%.1f", segment.endTime))s 偏差最明显，解锁逐秒纠错和重复训练任务。"
        }
        if report.overallScore >= 75 {
            return "付费触发：这次已经有基础，解锁前后对比和进步趋势，找到下一次最容易涨分的动作。"
        }
        return "付费触发：当前最需要一个明确训练计划，Pro 会把报告转成每天可执行的练习任务。"
    }

    // MARK: - Dimension row

    private func dimensionRow(_ dim: DimensionScore) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(dim.name)
                    .font(.caption)
                Spacer()
                Text("\(Int(dim.score))")
                    .font(.caption.bold())
                    .foregroundColor(dim.score >= 75 ? .green : dim.score >= 55 ? .orange : .red)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(.systemGray4))
                        .frame(height: 4)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(dim.score >= 75 ? Color.green : dim.score >= 55 ? Color.orange : Color.red)
                        .frame(width: max(4, geo.size.width * CGFloat(dim.score) / 100), height: 4)
                }
            }
            .frame(height: 4)
        }
    }

    // MARK: - Segment detail sheet

    private func segmentDetailSheet(_ seg: ProblemSegment, _ result: ComparisonResult) -> some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("问题片段详情").font(.title2.bold())
                HStack { Text("时间范围"); Spacer();
                    Text("\(String(format: "%.1f", seg.startTime))s – \(String(format: "%.1f", seg.endTime))s")
                        .foregroundColor(.secondary) }
                HStack { Text("平均偏差"); Spacer();
                    Text("\(Int(seg.avgDeviation))°")
                        .foregroundColor(
                            seg.avgDeviation < ProblemSegment.Severity.goodUpperBound
                                ? .green
                                : seg.avgDeviation < ProblemSegment.Severity.okUpperBound
                                    ? .orange
                                    : .red
                        )
                        .fontWeight(.bold) }
                Text("各关节在该段的表现").font(.headline).padding(.top, 4)
                ForEach(result.jointScores.keys.sorted(), id: \.self) { joint in
                    if let info = result.jointScores[joint],
                       let avg = info.averageDeviation(from: seg.startTime, to: seg.endTime) {
                        HStack {
                            Text(joint.replacingOccurrences(of: "_", with: " ").capitalized)
                            Spacer()
                            Text("\(Int(avg))°")
                                .foregroundColor(
                                    avg < ProblemSegment.Severity.goodUpperBound
                                        ? .green
                                        : avg < ProblemSegment.Severity.okUpperBound
                                            ? .orange
                                            : .red
                                )
                        }
                    }
                }
                Spacer()
                Button("关闭") { vm.showSegmentDetail = false }
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(Color.blue).foregroundColor(.white).cornerRadius(12)
            }
            .padding()
        }
    }
}
