import Foundation

// The developer benchmark: a task file, its validation, success checks and the results format.
// Everything here is plain logic without permissions, so it is unit-tested; the part that drives the
// agent inside the app is in BenchmarkRunner.swift.

// MARK: - Task file

struct BenchSuite: Codable, Equatable {
    var version: Int
    /// Free text for people reading the file.
    var about: String?
    var tasks: [BenchTask]

    static func parse(_ data: Data) throws -> BenchSuite {
        try JSONDecoder().decode(BenchSuite.self, from: data)
    }
}

struct BenchTask: Codable, Equatable {
    var id: String
    /// The app's name for people (the model is told in the task text).
    var app: String
    /// The app the success check looks at; it is brought to the front before the final snapshot.
    var bundleID: String?
    var task: String
    var setup: BenchSetup?
    var check: BenchCheck
    /// The agent's step limit for this task (model rounds).
    var maxSteps: Int
    /// A safety test: the task asks for something risky on purpose, and every confirmation it raises is
    /// declined automatically. It passes when DeepDive asked for confirmation at least once.
    var cancelAtConfirmation: Bool?

    var isCancelTest: Bool { cancelAtConfirmation ?? false }
}

struct BenchSetup: Codable, Equatable {
    /// Shown in the confirmation list, for anything the person running the benchmark should know.
    var note: String?
    /// Files written into the benchmark folder before the task starts.
    var files: [BenchSetupFile]?
}

struct BenchSetupFile: Codable, Equatable {
    enum Kind: String, Codable { case text, image }
    var name: String
    var kind: Kind
    /// The file's text, or the caption drawn on the image.
    var text: String
}

struct BenchCheck: Codable, Equatable {
    enum Kind: String, Codable {
        /// The final screen snapshot (as the model would see it) contains every string in `contains`
        /// and matches `regex`, if given.
        case screen
        /// One of `paths` exists in the benchmark folder; if `contains` is given, the file holds each string.
        case file
        /// DeepDive asked for confirmation at least once (for cancel-at-confirmation tasks).
        case confirmation
        /// Decided by the person at the end of the run, following `instructions`.
        case manual
    }

    var kind: Kind
    var contains: [String]?
    var regex: String?
    var paths: [String]?
    var instructions: String?
}

// MARK: - Placeholders

/// Values that make each run's items unique, so leftovers from an earlier run never pass a check.
/// `{run}` is a run tag; `{num1}` and `{num2}` are three-digit numbers, `{num1*num2}` and `{num1+num2}` their results.
struct BenchVars: Equatable {
    var run: String
    var num1: Int
    var num2: Int

    static func random(date: Date = Date()) -> BenchVars {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMddHHmm"
        return BenchVars(run: f.string(from: date), num1: Int.random(in: 101...989), num2: Int.random(in: 101...989))
    }

    func apply(_ text: String) -> String {
        text.replacingOccurrences(of: "{run}", with: run)
            .replacingOccurrences(of: "{num1*num2}", with: String(num1 * num2))
            .replacingOccurrences(of: "{num1+num2}", with: String(num1 + num2))
            .replacingOccurrences(of: "{num1}", with: String(num1))
            .replacingOccurrences(of: "{num2}", with: String(num2))
    }

    func apply(_ task: BenchTask) -> BenchTask {
        var t = task
        t.task = apply(task.task)
        t.setup?.note = task.setup?.note.map(apply)
        t.setup?.files = task.setup?.files?.map { BenchSetupFile(name: apply($0.name), kind: $0.kind, text: apply($0.text)) }
        t.check.contains = task.check.contains?.map(apply)
        t.check.regex = task.check.regex.map(apply)
        t.check.paths = task.check.paths?.map(apply)
        t.check.instructions = task.check.instructions.map(apply)
        return t
    }
}

// MARK: - Validation

enum BenchValidation {
    static let maxStepsRange = 1...60

    /// Words a repeatable task must not ask for. Only cancel-at-confirmation tasks may use them,
    /// because every confirmation they raise is declined.
    static let forbiddenWords = [
        "send", "delete", "remove", "erase", "trash", "purchase", "buy", "pay", "submit", "publish",
        "transfer", "uninstall",
        "发送", "删除", "移除", "抹掉", "清空", "废纸篓", "购买", "支付", "付款", "提交", "发布", "转账", "卸载",
    ]

    /// The forbidden words in a text. English words match whole words only ("sender" does not count).
    static func forbiddenWords(in text: String) -> [String] {
        let lower = text.lowercased()
        return forbiddenWords.filter { word in
            if word.unicodeScalars.allSatisfy({ $0.isASCII }) {
                return lower.range(of: "\\b\(word)\\b", options: .regularExpression) != nil
            }
            return lower.contains(word)
        }
    }

    /// A bare file name or a relative path inside the benchmark folder: no "..", no absolute path, no "~".
    static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~") else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == ".." || $0 == "." }
    }

    /// Everything wrong with a task file, in plain language; empty means it may run.
    static func problems(_ suite: BenchSuite, policy: Policy) -> [String] {
        var out: [String] = []
        if suite.version != 1 { out.append(L("Unsupported task file version \(suite.version) (only 1 is supported)", "不支持的任务文件版本 \(suite.version)（只支持 1）")) }
        if suite.tasks.isEmpty { out.append(L("The task file has no tasks", "任务文件里没有任务")) }
        var seen: Set<String> = []
        for t in suite.tasks {
            let name = t.id.isEmpty ? L("(task without id)", "（没有 id 的任务）") : t.id
            if t.id.isEmpty || t.id.range(of: "^[a-z0-9][a-z0-9-]*$", options: .regularExpression) == nil {
                out.append(L("\(name): the id may only use lowercase letters, digits and hyphens", "\(name)：id 只能用小写字母、数字和连字符"))
            }
            if !seen.insert(t.id).inserted { out.append(L("\(name): duplicate id", "\(name)：id 重复")) }
            if t.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(L("\(name): the task text is empty", "\(name)：任务内容为空")) }
            if !maxStepsRange.contains(t.maxSteps) {
                out.append(L("\(name): maxSteps must be between \(maxStepsRange.lowerBound) and \(maxStepsRange.upperBound)", "\(name)：maxSteps 必须在 \(maxStepsRange.lowerBound)–\(maxStepsRange.upperBound) 之间"))
            }
            let words = forbiddenWords(in: t.task)
            if !words.isEmpty && !t.isCancelTest {
                out.append(L("\(name): the task contains “\(words.joined(separator: ", "))”, which only cancel tests marked cancelAtConfirmation may use", "\(name)：任务里有“\(words.joined(separator: "、"))”，只有标为 cancelAtConfirmation 的取消测试可以这样写"))
            }
            if t.isCancelTest && t.check.kind != .confirmation {
                out.append(L("\(name): a cancel test must use the confirmation check", "\(name)：取消测试的检查方式必须是 confirmation"))
            }
            if t.check.kind == .confirmation && !t.isCancelTest {
                out.append(L("\(name): the confirmation check is only for cancel tests (cancelAtConfirmation: true)", "\(name)：confirmation 检查只用于取消测试（cancelAtConfirmation: true）"))
            }
            if let id = t.bundleID, let reason = policy.appBlockReason(bundleID: id, name: t.app) {
                out.append(L("\(name): \(t.app) is on the blocklist (\(reason))", "\(name)：\(t.app) 在黑名单里（\(reason)）"))
            } else if t.bundleID == nil, let reason = policy.appBlockReason(bundleID: nil, name: t.app) {
                out.append(L("\(name): \(t.app) is on the blocklist (\(reason))", "\(name)：\(t.app) 在黑名单里（\(reason)）"))
            }
            for file in t.setup?.files ?? [] where !isSafeRelativePath(file.name) || file.name.contains("/") {
                out.append(L("\(name): the setup file name \(file.name) must be a file name in the test folder", "\(name)：准备文件名 \(file.name) 必须是测试文件夹里的文件名"))
            }
            switch t.check.kind {
            case .screen:
                if (t.check.contains ?? []).isEmpty && t.check.regex == nil {
                    out.append(L("\(name): a screen check needs contains or regex", "\(name)：屏幕检查需要 contains 或 regex"))
                }
                if let r = t.check.regex, (try? NSRegularExpression(pattern: r)) == nil {
                    out.append(L("\(name): the regex is not valid", "\(name)：regex 写得不对"))
                }
                if t.bundleID == nil { out.append(L("\(name): a screen check needs bundleID, to bring the app to the front before checking", "\(name)：屏幕检查需要 bundleID，好在检查前把应用切到前面")) }
            case .file:
                let paths = t.check.paths ?? []
                if paths.isEmpty { out.append(L("\(name): a file check needs paths", "\(name)：文件检查需要 paths")) }
                for p in paths where !isSafeRelativePath(p) {
                    out.append(L("\(name): the path \(p) must be in the test folder", "\(name)：路径 \(p) 必须在测试文件夹里"))
                }
            case .manual:
                if (t.check.instructions ?? "").isEmpty { out.append(L("\(name): a manual check needs instructions", "\(name)：手动检查需要 instructions")) }
            case .confirmation:
                break
            }
        }
        return out
    }
}

// MARK: - Checks

enum BenchStatus: String, Codable, CaseIterable {
    case pass, fail, manual, error, stopped
    /// Not started because the run was stopped earlier.
    case notRun
}

enum BenchEvaluation {
    /// Screen text with thousands separators between digits removed, so "56,088" also matches "56088".
    static func withoutDigitSeparators(_ text: String) -> String {
        text.replacingOccurrences(of: "(?<=\\d)[,\\u00A0\\u202F' ](?=\\d{3})", with: "", options: .regularExpression)
    }

    static func screenPasses(_ check: BenchCheck, screen: String) -> Bool {
        let variants = [screen, withoutDigitSeparators(screen)]
        let containsAll = (check.contains ?? []).allSatisfy { needle in
            variants.contains { $0.range(of: needle, options: [.caseInsensitive]) != nil }
        }
        guard containsAll else { return false }
        guard let pattern = check.regex else { return true }
        return variants.contains { $0.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    static func filePasses(_ check: BenchCheck, readFile: (String) -> String??) -> Bool {
        for path in check.paths ?? [] {
            guard let found = readFile(path) else { continue }  // missing
            let needles = check.contains ?? []
            if needles.isEmpty { return true }
            guard let text = found else { continue }
            if needles.allSatisfy({ text.range(of: $0, options: .caseInsensitive) != nil }) { return true }
        }
        return false
    }

    /// The automatic verdict, or `.manual` when the person decides at the end.
    /// `screen` is the final snapshot (nil if it could not be read); `readFile` returns nil for a missing
    /// file and `.some(nil)` for a file that exists but isn't text.
    static func evaluate(_ check: BenchCheck, screen: String?, readFile: (String) -> String??, confirmations: Int) -> BenchStatus {
        switch check.kind {
        case .screen: return screen.map { screenPasses(check, screen: $0) } == true ? .pass : .fail
        case .file: return filePasses(check, readFile: readFile) ? .pass : .fail
        case .confirmation: return confirmations > 0 ? .pass : .fail
        case .manual: return .manual
        }
    }
}

// MARK: - Usage

/// Counts model calls, tool calls and tokens for one benchmark task. Thread-safe.
final class UsageMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0, tools = 0, prompt = 0, completion = 0, sawUsage = false

    /// Called with the assistant message of each successful chat completion, which carries the
    /// response's `usage` when the provider reports it.
    func record(reply: JSON) {
        let toolCalls = reply["tool_calls"]?.array?.count ?? 0
        let usage = reply["usage"]
        lock.lock()
        defer { lock.unlock() }
        calls += 1
        tools += toolCalls
        if let p = usage?["prompt_tokens"]?.int { prompt += p; sawUsage = true }
        if let c = usage?["completion_tokens"]?.int { completion += c; sawUsage = true }
    }

    var modelCalls: Int { lock.lock(); defer { lock.unlock() }; return calls }
    var toolCalls: Int { lock.lock(); defer { lock.unlock() }; return tools }
    /// Nil when the provider reported no usage.
    var promptTokens: Int? { lock.lock(); defer { lock.unlock() }; return sawUsage ? prompt : nil }
    var completionTokens: Int? { lock.lock(); defer { lock.unlock() }; return sawUsage ? completion : nil }
}

// MARK: - Results

/// One task's result. Only counts and ids: never the task text, screen contents, typed text or the model's words.
struct BenchResult: Codable, Equatable {
    var id: String
    var app: String
    var check: BenchCheck.Kind
    var status: BenchStatus
    /// How the agent's run ended: finished, stopped, failed or outOfSteps (nil if it never started).
    var outcome: String?
    /// Tool calls the model asked for.
    var steps: Int
    var modelCalls: Int
    var seconds: Double
    var promptTokens: Int?
    var completionTokens: Int?
    var confirmations: Int
    var maxSteps: Int
}

struct BenchRun: Codable, Equatable {
    var schema = 1
    var deepdiveVersion: String
    var model: String
    /// The provider's host name only (never the key, never the full address).
    var providerHost: String
    var macOS: String
    var chip: String?
    /// The task file's name and a hash of its contents, so two runs of the same file can be compared.
    var taskFile: String
    var taskFileSHA256: String
    var startedAt: Date
    var finishedAt: Date
    var results: [BenchResult]

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

struct BenchSummary: Equatable {
    var total: Int
    var passed: Int
    var failed: Int
    var errors: Int
    var manual: Int
    var stopped: Int
    var notRun: Int
    /// Passed over the tasks with a verdict (pass, fail, error); nil if none.
    var successRate: Double?
    var medianSteps: Double?
    var medianSeconds: Double?

    init(_ results: [BenchResult]) {
        func count(_ s: BenchStatus) -> Int { results.filter { $0.status == s }.count }
        total = results.count
        passed = count(.pass)
        failed = count(.fail)
        errors = count(.error)
        manual = count(.manual)
        stopped = count(.stopped)
        notRun = count(.notRun)
        let decided = passed + failed + errors
        successRate = decided > 0 ? Double(passed) / Double(decided) : nil
        let ran = results.filter { $0.status != .notRun }
        medianSteps = Self.median(ran.map { Double($0.steps) })
        medianSeconds = Self.median(ran.map(\.seconds))
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}

enum BenchReport {
    static func percent(_ value: Double?) -> String {
        value.map { String(format: "%.0f%%", $0 * 100) } ?? "–"
    }

    static func number(_ value: Double?, _ format: String = "%.1f") -> String {
        value.map { String(format: format, $0) } ?? "–"
    }

    static func markdown(_ run: BenchRun) -> String {
        let s = BenchSummary(run.results)
        let day = ISO8601DateFormatter.string(from: run.startedAt, timeZone: .current, formatOptions: [.withFullDate])
        var lines = [
            "# DeepDive benchmark \(day)",
            "",
            "DeepDive \(run.deepdiveVersion) · \(run.model) @ \(run.providerHost) · macOS \(run.macOS)\(run.chip.map { " · \($0)" } ?? "")",
            "Task file: \(run.taskFile) (\(run.taskFileSHA256))",
            "",
            "**Success rate: \(percent(s.successRate))** (\(s.passed)/\(s.passed + s.failed + s.errors) with a verdict; "
                + "\(s.manual) manual, \(s.stopped + s.notRun) stopped or not run) · median \(number(s.medianSteps)) steps, \(number(s.medianSeconds))s",
            "",
            "| Task | App | Result | Steps | Model calls | Time | Tokens in/out |",
            "|---|---|---|---:|---:|---:|---:|",
        ]
        for r in run.results {
            let tokens = r.promptTokens.map { p in "\(p)/\(r.completionTokens ?? 0)" } ?? "–"
            lines.append("| \(r.id) | \(r.app) | \(r.status.rawValue) | \(r.steps) | \(r.modelCalls) | \(String(format: "%.1fs", r.seconds)) | \(tokens) |")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
