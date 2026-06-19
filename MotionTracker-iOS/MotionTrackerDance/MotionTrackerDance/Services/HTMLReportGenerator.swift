import Foundation
import UIKit
import Accelerate

/// Generates a self-contained HTML report (Step 6A).
/// Produces a multi-dimension evaluation with scorecards, joint breakdown, problem segments, and training summary.
final class HTMLReportGenerator {

    static func generate(result: ComparisonResult, report: EvaluationReport) -> String {
        let jointCardsHTML = jointCards(result)
        let segmentsHTML = problemSegments(result)
        let dimensionHTML = dimensionCards(report)
        let summaryHTML = summarySection(report)
        let suggestionsHTML = trainingSuggestions(report)

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>舞蹈比对报告 - Motion Tracker</title>
        <style>
            * { margin: 0; padding: 0; box-sizing: border-box; }
            body { font-family: -apple-system, 'PingFang SC', 'Helvetica Neue', sans-serif;
                   background: #f0f2f5; color: #1a1a2e; padding: 16px; line-height: 1.6; }
            .container { max-width: 800px; margin: 0 auto; }
            h1 { font-size: 24px; margin-bottom: 4px; }
            .subtitle { color: #888; font-size: 13px; margin-bottom: 20px; }
            .card { background: white; border-radius: 14px; padding: 20px;
                    margin-bottom: 14px; box-shadow: 0 1px 6px rgba(0,0,0,0.05); }

            /* ── Summary Section ── */
            .overall-score-row { display: flex; align-items: center; gap: 20px; margin-bottom: 16px; }
            .score-circle { width: 90px; height: 90px; border-radius: 50%;
                display: flex; flex-direction: column; align-items: center; justify-content: center;
                font-weight: 800; font-size: 32px; color: white; flex-shrink: 0; }
            .score-label { font-size: 11px; font-weight: 500; opacity: 0.9; }
            .summary-text { font-size: 14px; color: #444; line-height: 1.7; }
            .issue-list { margin-top: 10px; }
            .issue-item { padding: 6px 0; font-size: 13px; border-bottom: 1px solid #f0f0f0; display: flex; gap: 8px; }
            .issue-item:last-child { border: none; }
            .badge { display: inline-block; padding: 3px 10px; border-radius: 20px;
                     font-size: 11px; font-weight: 600; flex-shrink: 0; }
            .badge-danger { background: #ffebee; color: #c62828; }
            .badge-good { background: #e8f5e9; color: #2e7d32; }

            /* ── Dimension Cards ── */
            .dim-grid { display: flex; flex-direction: column; gap: 10px; }
            .dim-card { border-radius: 12px; padding: 16px; border-left: 5px solid; }
            .dim-header { display: flex; justify-content: space-between; align-items: center; margin-bottom: 6px; }
            .dim-name { font-size: 16px; font-weight: 700; }
            .dim-score { font-size: 28px; font-weight: 800; }
            .dim-feedback { font-size: 13px; color: #555; margin-bottom: 6px; }
            .dim-suggestion { font-size: 12px; color: #1a73e8; padding-left: 12px; border-left: 2px solid #1a73e8; margin-top: 4px; }
            .dim-bar-wrap { height: 6px; background: #e0e0e0; border-radius: 3px; margin-top: 8px; overflow: hidden; }
            .dim-bar-fill { height: 100%; border-radius: 3px; }

            /* ── Joint Cards ── */
            .joint-grid { display: grid; grid-template-columns: 1fr 1fr; gap: 10px; }
            @media (max-width: 480px) { .joint-grid { grid-template-columns: 1fr; } }
            .joint-card { background: #f8f9fc; border-radius: 10px; padding: 14px; }
            .joint-card .name { font-size: 12px; color: #888; }
            .joint-card .score { font-size: 26px; font-weight: 700; margin: 2px 0; }
            .joint-card .bar { height: 5px; background: #eee; border-radius: 3px; overflow: hidden; }
            .joint-card .bar-fill { height: 100%; border-radius: 3px; }

            /* ── Problem Segments ── */
            .segment-bar-wrap { height: 22px; display: flex; border-radius: 11px; overflow: hidden; margin: 10px 0; }
            .seg-g { background: #4caf50; }
            .seg-o { background: #ff9800; }
            .seg-r { background: #f44336; }
            .seg-table { width: 100%; font-size: 12px; border-collapse: collapse; }
            .seg-table th { text-align: left; color: #888; padding: 4px 8px; }
            .seg-table td { padding: 4px 8px; border-top: 1px solid #f0f0f0; }

            /* ── Suggestions ── */
            .suggest-item { padding: 8px 0; font-size: 13px; border-bottom: 1px solid #f0f0f0; display: flex; gap: 6px; }
            .suggest-item:last-child { border: none; }
            .suggest-dot { color: #1a73e8; font-weight: 700; flex-shrink: 0; }
        </style>
        </head>
        <body>
        <div class="container">
            <h1>舞蹈比对报告</h1>
            <p class="subtitle">参考 \(String(format: "%.1f", result.referenceDuration))s · 练习 \(String(format: "%.1f", result.practiceDuration))s</p>

            <!-- Overall Score + Summary -->
            <div class="card">
                \(summaryHTML)
            </div>

            <!-- Five Dimension Scorecards -->
            <div class="card">
                <h2 style="font-size:16px; margin-bottom:14px; color:#333;">五维能力评估</h2>
                <div class="dim-grid">
                    \(dimensionHTML)
                </div>
            </div>

            <!-- Joint Detail -->
            <div class="card">
                <h2 style="font-size:16px; margin-bottom:12px; color:#333;">八关节详细得分</h2>
                <div class="joint-grid">\(jointCardsHTML)</div>
            </div>

            <!-- Problem Segments -->
            <div class="card">
                <h2 style="font-size:16px; margin-bottom:10px; color:#333;">问题片段标注</h2>
                \(segmentsHTML)
            </div>

            <!-- Training Suggestions -->
            <div class="card">
                <h2 style="font-size:16px; margin-bottom:10px; color:#333;">针对性训练建议</h2>
                \(suggestionsHTML)
            </div>
        </div>
        </body>
        </html>
        """
    }

    static func writeFile(result: ComparisonResult, report: EvaluationReport) throws -> URL {
        let url = TemporaryFileStore.makeURL(prefix: "report", fileExtension: "html")
        try generate(result: result, report: report).write(
            to: url,
            atomically: true,
            encoding: .utf8
        )
        return url
    }

    // MARK: - Summary Section

    private static func summarySection(_ report: EvaluationReport) -> String {
        let scoreColor = report.overallScore >= 75 ? "#4caf50" : report.overallScore >= 55 ? "#ff9800" : "#f44336"
        let grade = report.overallScore >= 88 ? "优秀" : report.overallScore >= 75 ? "良好" : report.overallScore >= 55 ? "有潜力" : "继续打磨"

        var criticalHTML = ""
        for issue in report.criticalIssues {
            criticalHTML += "<div class=\"issue-item\"><span class=\"badge badge-danger\">优先提升</span>\(issue)</div>"
        }
        var strengthHTML = ""
        for s in report.strengths {
            strengthHTML += "<div class=\"issue-item\"><span class=\"badge badge-good\">优势</span>\(s)</div>"
        }

        return """
        <div class="overall-score-row">
            <div class="score-circle" style="background:\(scoreColor);">
                <span>\(Int(report.overallScore))</span>
                <span class="score-label">\(grade)</span>
            </div>
            <div>
                <div class="summary-text">\(report.overallSummary)</div>
            </div>
        </div>
        <div class="issue-list">
            \(criticalHTML)
            \(strengthHTML)
        </div>
        """
    }

    // MARK: - Dimension Cards

    private static func dimensionCards(_ report: EvaluationReport) -> String {
        report.dimensions.map { dim in
            let color: String = dim.score >= 75 ? "#4caf50" : dim.score >= 55 ? "#ff9800" : "#f44336"
            let bg: String = dim.score >= 75 ? "#f1f8e9" : dim.score >= 55 ? "#fff8e1" : "#ffebee"
            var suggestionsHTML = ""
            for s in dim.suggestions {
                suggestionsHTML += "<div class=\"dim-suggestion\">💡 \(s)</div>"
            }
            return """
            <div class="dim-card" style="background:\(bg); border-left-color:\(color);">
                <div class="dim-header">
                    <span class="dim-name">\(dim.name)</span>
                    <span class="dim-score" style="color:\(color);">\(Int(dim.score))<span style="font-size:14px;">分</span></span>
                </div>
                <div class="dim-feedback">\(dim.feedback)</div>
                \(suggestionsHTML)
                <div class="dim-bar-wrap"><div class="dim-bar-fill" style="width:\(dim.score)%; background:\(color);"></div></div>
            </div>
            """
        }.joined(separator: "\n")
    }

    // MARK: - Training Suggestions

    private static func trainingSuggestions(_ report: EvaluationReport) -> String {
        var all: [String] = []
        for dim in report.dimensions {
            for s in dim.suggestions {
                all.append("<span style=\"color:#888; font-size:11px;\">[\(dim.name)]</span> \(s)")
            }
        }
        if all.isEmpty { return "<p style=\"color:#666; font-size:14px;\">整体表现不错，保持训练频率。</p>" }
        return all.map { "<div class=\"suggest-item\"><span class=\"suggest-dot\">→</span>\($0)</div>" }.joined(separator: "\n")
    }

    // MARK: - Joint Cards (unchanged logic, cleaned markup)

    private static func jointCards(_ result: ComparisonResult) -> String {
        result.jointScores.keys.sorted().compactMap { joint -> String? in
            guard let info = result.jointScores[joint] else { return nil }
            let name = joint.replacingOccurrences(of: "_", with: " ").capitalized
            let score = Int(info.score)
            let color = info.score >= 85 ? "#4caf50" : info.score >= 70 ? "#ff9800" : "#f44336"
            return """
            <div class="joint-card">
                <div class="name">\(name)</div>
                <div class="score" style="color:\(color)">\(score)</div>
                <div class="bar"><div class="bar-fill" style="width:\(score)%; background:\(color)"></div></div>
            </div>
            """
        }.joined(separator: "\n")
    }

    // MARK: - Problem Segments

    private static func problemSegments(_ result: ComparisonResult) -> String {
        guard !result.problemSegments.isEmpty else {
            return "<p style=\"color:#666; font-size:13px;\">未检测到明显偏差片段。</p>"
        }

        let totalDuration = result.practiceDuration > 0 ? result.practiceDuration : 60

        var barHTML = "<div class=\"segment-bar-wrap\">"
        var tableHTML = "<table class=\"seg-table\"><tr><th>时间段</th><th>偏差</th><th>等级</th></tr>"

        for seg in result.problemSegments {
            let pct = max(3, (seg.endTime - seg.startTime) / totalDuration * 100)
            let cls: String
            let badge: String
            switch seg.severity {
            case .good: cls = "seg-g"; badge = "<span class=\"badge badge-good\">良好</span>"
            case .ok:   cls = "seg-o"; badge = "<span class=\"badge badge-danger\">需改进</span>"
            case .bad:  cls = "seg-r"; badge = "<span class=\"badge badge-danger\">重点关注</span>"
            }
            barHTML += "<div class=\"\(cls)\" style=\"width:\(String(format: "%.1f", pct))%\"></div>"
            tableHTML += "<tr><td>\(String(format: "%.1f", seg.startTime))s – \(String(format: "%.1f", seg.endTime))s</td><td>\(Int(seg.avgDeviation))°</td><td>\(badge)</td></tr>"
        }
        barHTML += "</div>"
        tableHTML += "</table>"
        return barHTML + tableHTML
    }
}
