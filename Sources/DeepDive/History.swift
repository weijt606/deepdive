import Foundation

/// How a task in the history ended.
enum HistoryResult: String, Codable, CaseIterable {
    case done, failed, stopped, outOfSteps, interrupted

    init(_ outcome: RunOutcome, interrupted: Bool) {
        switch outcome {
        case .finished: self = .done
        case .failed: self = .failed
        case .outOfSteps: self = .outOfSteps
        case .stopped: self = interrupted ? .interrupted : .stopped
        }
    }

    var title: String {
        switch self {
        case .done: L("Done", "完成")
        case .failed: L("Failed", "出错")
        case .stopped: L("Stopped", "已停止")
        case .outOfSteps: L("Out of steps", "步数用完")
        case .interrupted: L("Interrupted by a new task", "被新指令打断")
        }
    }

    var symbol: String {
        switch self {
        case .done: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .stopped: "stop.circle"
        case .outOfSteps: "hourglass"
        case .interrupted: "arrow.uturn.right.circle"
        }
    }
}

/// One past task. Only the task text (redacted), how it ended and some numbers: never screen content,
/// the model's summary or text typed for you.
struct HistoryEntry: Codable, Equatable, Identifiable {
    var id = UUID()
    var task: String
    var result: HistoryResult
    var started: Date
    var duration: TimeInterval
    var steps: Int
    var viaVoice: Bool

    static let maxTaskLength = 500

    /// Builds an entry with secrets in the task text redacted.
    static func make(task: String, result: HistoryResult, started: Date, ended: Date, steps: Int, viaVoice: Bool) -> HistoryEntry {
        var text = Policy.redact(task.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.count > maxTaskLength { text = String(text.prefix(maxTaskLength - 1)) + "…" }
        return HistoryEntry(task: text, result: result, started: started, duration: max(0, ended.timeIntervalSince(started)),
                            steps: max(0, steps), viaVoice: viaVoice)
    }
}

/// The local task history: Application Support/DeepDive/history.json, readable only by you. Newest first,
/// at most `cap` entries. Nothing here leaves the Mac.
@MainActor
final class TaskHistory: ObservableObject {
    nonisolated static let cap = 200
    static let defaultURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("DeepDive/history.json")

    @Published private(set) var entries: [HistoryEntry]
    /// Where the history is saved; nil keeps it in memory only (previews and tests).
    let fileURL: URL?

    init(fileURL: URL?) {
        self.fileURL = fileURL
        entries = fileURL.flatMap { try? Data(contentsOf: $0) }.map(Self.decode) ?? []
    }

    func record(_ entry: HistoryEntry) {
        entries = Self.adding(entry, to: entries)
        save()
    }

    /// Deletes every entry and the file.
    func clear() {
        entries = []
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    nonisolated static func adding(_ entry: HistoryEntry, to entries: [HistoryEntry], cap: Int = cap) -> [HistoryEntry] {
        Array(([entry] + entries).prefix(cap))
    }

    nonisolated static func encode(_ entries: [HistoryEntry]) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(entries)) ?? Data("[]".utf8)
    }

    /// An unreadable file counts as an empty history.
    nonisolated static func decode(_ data: Data) -> [HistoryEntry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return Array(((try? decoder.decode([HistoryEntry].self, from: data)) ?? []).prefix(cap))
    }

    private func save() {
        guard let fileURL else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? Self.encode(entries).write(to: fileURL, options: .atomic)) != nil else { return }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
