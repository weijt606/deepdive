import Foundation
import Testing

@testable import deepdive

private func entry(_ task: String, _ result: HistoryResult = .done, at seconds: TimeInterval = 1_800_000_000) -> HistoryEntry {
    let start = Date(timeIntervalSince1970: seconds)
    return .make(task: task, result: result, started: start, ended: start.addingTimeInterval(12.4), steps: 5, viaVoice: false)
}

@Suite("Task history")
struct HistoryTests {
    @Test func encodeDecodeRoundTrip() {
        let entries = [entry("打开备忘录", .done), entry("在 Safari 里搜索 DeepSeek", .stopped, at: 1_800_000_100)]
        #expect(TaskHistory.decode(TaskHistory.encode(entries)) == entries)
    }

    @Test func unreadableFileIsEmptyHistory() {
        #expect(TaskHistory.decode(Data("{".utf8)).isEmpty)
    }

    @Test func secretsInTheTaskAreRedacted() {
        let e = entry("登录，密码 password=hunter2hunter2 然后用 sk-abcdefghijklmnopqrstuvwx 调接口")
        #expect(!e.task.contains("hunter2"))
        #expect(!e.task.contains("sk-abcdefghijklmnopqrstuvwx"))
        #expect(e.task.contains("[REDACTED]"))
    }

    @Test func storesOnlyTheseFields() throws {
        let json = try #require(String(data: TaskHistory.encode([entry("打开备忘录")]), encoding: .utf8))
        for key in ["\"task\"", "\"result\"", "\"started\"", "\"duration\"", "\"steps\"", "\"viaVoice\"", "\"id\""] {
            #expect(json.contains(key))
        }
        let object = try #require(try JSONSerialization.jsonObject(with: TaskHistory.encode([entry("x")])) as? [[String: Any]])
        #expect(Set(object[0].keys) == ["id", "task", "result", "started", "duration", "steps", "viaVoice"])
    }

    @Test func durationAndLongTasks() {
        let e = entry(String(repeating: "长", count: 2000))
        #expect(e.task.count == HistoryEntry.maxTaskLength)
        #expect(abs(e.duration - 12.4) < 0.001)
    }

    @Test func newestFirstAndCapped() {
        var list: [HistoryEntry] = []
        for i in 0..<(TaskHistory.cap + 25) {
            list = TaskHistory.adding(entry("任务 \(i)"), to: list)
        }
        #expect(list.count == TaskHistory.cap)
        #expect(list.first?.task == "任务 \(TaskHistory.cap + 24)")
        #expect(TaskHistory.adding(entry("a"), to: [entry("b"), entry("c")], cap: 2).map(\.task) == ["a", "b"])
    }

    @Test func outcomeMapping() {
        #expect(HistoryResult(.finished, interrupted: false) == .done)
        #expect(HistoryResult(.stopped, interrupted: false) == .stopped)
        #expect(HistoryResult(.stopped, interrupted: true) == .interrupted)
        #expect(HistoryResult(.failed, interrupted: true) == .failed)
        #expect(HistoryResult(.outOfSteps, interrupted: false) == .outOfSteps)
    }

    @Test @MainActor func recordSaveLoadAndClear() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deepdive-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.json")
        let history = TaskHistory(fileURL: url)
        #expect(history.entries.isEmpty)
        history.record(entry("打开备忘录"))
        history.record(entry("打开日历", .failed))
        #expect(TaskHistory(fileURL: url).entries.map(\.task) == ["打开日历", "打开备忘录"])
        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
        history.clear()
        #expect(history.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(TaskHistory(fileURL: url).entries.isEmpty)
    }
}
