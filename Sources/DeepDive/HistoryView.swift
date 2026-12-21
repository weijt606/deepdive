import SwiftUI

/// One past task: what you asked, how it ended, when, how long and how many steps.
struct HistoryRow: View {
    let entry: HistoryEntry
    var compact = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: entry.result.symbol)
                .foregroundStyle(color)
                .font(.system(size: compact ? 11 : 13))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if entry.viaVoice { Image(systemName: "mic.fill").font(.system(size: 9)).foregroundStyle(.secondary) }
                    Text(entry.task).font(.system(size: compact ? 12 : 13)).lineLimit(compact ? 1 : 3)
                }
                Text(details).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .help(entry.task)
    }

    private var details: String {
        let time = entry.started.formatted(date: Calendar.current.isDateInToday(entry.started) ? .omitted : .abbreviated, time: .shortened)
        return L("\(entry.result.title) · \(time) · \(Self.duration(entry.duration)) · \(entry.steps) \(entry.steps == 1 ? "step" : "steps")", "\(entry.result.title) · \(time) · \(Self.duration(entry.duration)) · \(entry.steps) 步")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        return s < 60 ? L("\(s) s", "\(s) 秒") : L("\(s / 60) min \(s % 60) s", "\(s / 60) 分 \(s % 60) 秒")
    }

    private var color: Color {
        switch entry.result {
        case .done: .green
        case .failed: .red
        case .stopped, .interrupted: .orange
        case .outOfSteps: .secondary
        }
    }
}

/// The full task history, with L("Clear History", "清除历史").
struct HistoryListView: View {
    @ObservedObject var history: TaskHistory
    @AppStorage(PrefKey.historyEnabled) private var enabled = true
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Task History", "任务历史")).font(.title2.weight(.semibold))
                Text(L("Kept only on this Mac: the task text (secrets masked), result, time, duration and number of steps. Screen content, the model's replies and text typed for you are not kept.", "只保存在这台 Mac 上：任务内容（已遮盖密钥）、结果、时间、用时和步数。不保存屏幕内容、模型的回答和替你输入的文字。"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 12)

            if history.entries.isEmpty {
                Text(enabled ? L("No tasks yet.", "还没有任务记录。") : L("Task history is off. New tasks are not recorded.", "任务历史已关闭，新的任务不会被记录。"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(history.entries) { HistoryRow(entry: $0) }
                    }
                    .padding(12)
                }
                .frame(minHeight: 160, maxHeight: 340)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            }

            Toggle(L("Keep task history", "记录任务历史"), isOn: $enabled)
                .padding(.top, 12)
            HStack {
                Button(L("Clear History", "清除历史"), role: .destructive) { confirmClear = true }
                    .disabled(history.entries.isEmpty)
                Text(L("\(history.entries.count) entries, at most \(TaskHistory.cap) are kept", "共 \(history.entries.count) 条，最多保留 \(TaskHistory.cap) 条")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Done", "完成")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.top, 8)
        }
        .padding(24)
        .frame(width: 500)
        .confirmationDialog(L("Clear the whole task history?", "清除全部任务历史？"), isPresented: $confirmClear) {
            Button(L("Clear", "清除"), role: .destructive) { history.clear() }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text(L("This cannot be undone. Log files are not affected.", "清除后无法恢复。日志文件不受影响。"))
        }
    }
}
