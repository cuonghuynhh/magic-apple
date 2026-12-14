import AppKit
import Charts
import MagicCore
import SwiftUI

/// Observable state behind the memory detail window; updated on main.
final class MemoryModel: ObservableObject {
    @Published var swapMB = 0.0
    @Published var pressure = 1
    @Published var uptimeDays = 0.0
    @Published var assessment = MemoryAssessment()
    @Published var topConsumers: [(name: String, mb: Double)] = []
    @Published var checklist: [String] = []
    @Published var daily: [(day: String, swap: Double, leak: Double)] = []
    @Published var restartNotes: [String] = []
    @Published var adaptations: [String] = []
    @Published var scorecardText = "Chưa có cảnh báo nào."

    func gb(_ mb: Double) -> String {
        let g = mb / 1024
        return g >= 1
            ? String(format: "%.1f", g).replacingOccurrences(of: ".", with: ",") + " GB"
            : "\(Int(mb)) MB"
    }

    var statusText: String {
        switch assessment.recommendation {
        case .restart(let est):
            let names = assessment.leaks.prefix(2).map { memoryDisplayName($0.name) }.joined(separator: ", ")
            return "Có tiến trình của macOS đang rò rỉ bộ nhớ (\(names)). Khởi động lại sẽ giải phóng ~\(gb(est))."
        case .reduceApp(let name, let mb):
            return "Máy đang thiếu bộ nhớ vì \(memoryDisplayName(name)) dùng ~\(gb(mb)). Khởi động lại sẽ không giúp — đóng bớt ứng dụng này."
        case .none:
            return assessment.underPressure
                ? "Bộ nhớ đang hơi căng nhưng không có rò rỉ."
                : "Bộ nhớ bình thường."
        }
    }

    var pressureText: String {
        switch pressure {
        case 4: return "rất cao"
        case 2, 3: return "cao"
        default: return "bình thường"
        }
    }
}

private struct MemoryView: View {
    @ObservedObject var model: MemoryModel
    @State private var showAdvanced = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                now
                beforeRestart
                history
                scorecard
                adapted
                advanced
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 460, height: 560)
    }

    private var now: some View {
        GroupBox("Bây giờ") {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.statusText).fixedSize(horizontal: false, vertical: true)
                Text("Swap \(model.gb(model.swapMB)) · áp lực \(model.pressureText) · máy đã chạy \(Int(model.uptimeDays)) ngày")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(Array(model.topConsumers.enumerated()), id: \.offset) { i, c in
                    HStack {
                        Text("\(i + 1). \(c.name)")
                        Spacer()
                        Text(model.gb(c.mb)).monospacedDigit()
                    }
                    .font(.callout)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
    }

    private var beforeRestart: some View {
        GroupBox("Trước khi khởi động lại") {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(model.checklist.enumerated()), id: \.offset) { _, item in
                    Text("• \(item)").font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
    }

    private var history: some View {
        GroupBox("Lịch sử 30 ngày") {
            VStack(alignment: .leading, spacing: 8) {
                let rows = model.daily.suffix(30)
                if rows.isEmpty {
                    Text("Chưa có dữ liệu.").font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Chart {
                        ForEach(Array(rows), id: \.day) { d in
                            BarMark(x: .value("Ngày", dayLabel(d.day)),
                                    y: .value("GB", d.swap / 1024),
                                    width: .automatic)
                                .foregroundStyle(by: .value("Loại", "Swap"))
                                .position(by: .value("Loại", "Swap"))
                            BarMark(x: .value("Ngày", dayLabel(d.day)),
                                    y: .value("GB", d.leak / 1024),
                                    width: .automatic)
                                .foregroundStyle(by: .value("Loại", "Rò rỉ"))
                                .position(by: .value("Loại", "Rò rỉ"))
                        }
                    }
                    .chartForegroundStyleScale([
                        "Swap": Color.blue.opacity(0.7),
                        "Rò rỉ": Color.orange.opacity(0.85),
                    ])
                    .chartYAxisLabel("GB")
                    .frame(height: 130)
                }
                ForEach(model.restartNotes, id: \.self) { n in
                    Text(n).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
    }

    /// "2026-12-12" → "12/12"
    private func dayLabel(_ day: String) -> String {
        let parts = day.split(separator: "-")
        return parts.count == 3 ? "\(parts[2])/\(parts[1])" : day
    }

    private var scorecard: some View {
        GroupBox("Hiệu quả cảnh báo") {
            Text(model.scorecardText).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        }
    }

    private var adapted: some View {
        GroupBox("App đã tự điều chỉnh") {
            VStack(alignment: .leading, spacing: 5) {
                if model.adaptations.isEmpty {
                    Text("Chưa có gì — app sẽ tự học sau các lần khởi động lại.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(model.adaptations.suffix(6).reversed(), id: \.self) { n in
                    Text("• \(n)").font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
    }

    private var advanced: some View {
        DisclosureGroup("Nâng cao", isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.assessment.leaks, id: \.name) { l in
                    HStack {
                        Text("sudo killall \(l.name)")
                            .font(.system(.callout, design: .monospaced))
                        Spacer()
                        Button("Sao chép") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("sudo killall \(l.name)",
                                                           forType: .string)
                        }
                        .controlSize(.small)
                    }
                }
                if model.assessment.leaks.isEmpty {
                    Text("sudo killall fseventsd")
                        .font(.system(.callout, design: .monospaced))
                }
                Text("macOS tự chạy lại nó; Spotlight/Time Machine có thể quét lại một lúc, máy hơi nóng.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Loại thư mục node_modules/worktree khỏi Spotlight giúp giảm tải Spotlight (mds), nhưng có thể không ngăn fseventsd rò rỉ.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 6)
        }
    }
}

/// "Chi tiết bộ nhớ" — floating panel hosting the SwiftUI report.
final class MemoryWindow: NSPanel {
    init(model: MemoryModel) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 460, height: 560),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "Bộ nhớ"
        isFloatingPanel = true
        contentViewController = NSHostingController(rootView: MemoryView(model: model))
    }

    func present() {
        center()
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
