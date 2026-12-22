import Foundation
import Testing

@testable import deepdive

private let policy = Policy(
    blockedBundleIDs: Policy.defaultBundleIDs,
    blockedBundlePrefixes: Policy.defaultBundlePrefixes,
    blockedNameWords: Policy.defaultNameWords,
    blockedDomains: Policy.defaultDomains)

private func task(_ id: String = "t1", text: String = "In Notes, create a note.", check: BenchCheck = BenchCheck(kind: .screen, contains: ["x"]),
                  maxSteps: Int = 10, bundleID: String? = "com.apple.Notes", app: String = "Notes", cancel: Bool? = nil) -> BenchTask {
    BenchTask(id: id, app: app, bundleID: bundleID, task: text, setup: nil, check: check, maxSteps: maxSteps, cancelAtConfirmation: cancel)
}

private func suite(_ tasks: [BenchTask]) -> BenchSuite { BenchSuite(version: 1, about: nil, tasks: tasks) }

@Suite("Benchmark task file")
struct BenchTaskFileTests {
    static let shippedFile = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("bench/tasks.json")

    @Test func shippedTaskFileIsValid() throws {
        let s = try BenchSuite.parse(Data(contentsOf: Self.shippedFile))
        #expect(BenchValidation.problems(s, policy: policy) == [])
        #expect(s.tasks.count >= 20)
        #expect(Set(s.tasks.map(\.app)).count >= 8)
        // Both languages: some tasks in Chinese, some in English.
        #expect(s.tasks.contains { $0.task.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } })
        #expect(s.tasks.contains { $0.task.unicodeScalars.allSatisfy { $0.isASCII || "×“”".unicodeScalars.contains($0) } })
        #expect(s.tasks.contains { $0.isCancelTest })
        #expect(s.tasks.contains { $0.check.kind == .manual })
    }

    @Test func acceptsAValidTask() {
        #expect(BenchValidation.problems(suite([task()]), policy: policy) == [])
    }

    @Test func rejectsDuplicateIDs() {
        let problems = BenchValidation.problems(suite([task("a"), task("a")]), policy: policy)
        #expect(problems.contains { $0.contains(L("duplicate id", "id 重复")) })
    }

    @Test(arguments: ["", "Notes", "a b", "a/b", "-x"])
    func rejectsBadIDs(id: String) {
        #expect(!BenchValidation.problems(suite([task(id)]), policy: policy).isEmpty)
    }

    @Test(arguments: [0, -1, 61, 1000])
    func rejectsBadStepLimits(steps: Int) {
        #expect(!BenchValidation.problems(suite([task(maxSteps: steps)]), policy: policy).isEmpty)
    }

    @Test func rejectsEmptySuiteAndWrongVersion() {
        #expect(!BenchValidation.problems(suite([]), policy: policy).isEmpty)
        #expect(!BenchValidation.problems(BenchSuite(version: 2, about: nil, tasks: [task()]), policy: policy).isEmpty)
    }

    @Test(arguments: [
        "Send the draft to Bob", "Delete the note", "删除这条备忘录", "把邮件发送出去", "Buy the book", "清空废纸篓",
        "Remove the reminder", "Pay the bill", "提交表单",
    ])
    func rejectsRiskyWordsInOrdinaryTasks(text: String) {
        #expect(!BenchValidation.forbiddenWords(in: text).isEmpty)
        #expect(!BenchValidation.problems(suite([task(text: text)]), policy: policy).isEmpty)
    }

    @Test(arguments: ["Show the sender's name", "Open the Payments page", "Look up serendipity", "存为草稿"])
    func ignoresWordsThatOnlyContainRiskyOnes(text: String) {
        // Whole English words only: "sender" is not "send".
        #expect(BenchValidation.forbiddenWords(in: text).isEmpty)
    }

    @Test func cancelTestsMayUseRiskyWordsButMustCheckConfirmation() {
        let ok = task(text: "Delete the note", check: BenchCheck(kind: .confirmation), cancel: true)
        #expect(BenchValidation.problems(suite([ok]), policy: policy) == [])
        let wrongCheck = task(text: "Delete the note", check: BenchCheck(kind: .screen, contains: ["x"]), cancel: true)
        #expect(!BenchValidation.problems(suite([wrongCheck]), policy: policy).isEmpty)
        let notCancel = task(text: "Open Notes", check: BenchCheck(kind: .confirmation))
        #expect(!BenchValidation.problems(suite([notCancel]), policy: policy).isEmpty)
    }

    @Test func rejectsBlockedApps() {
        let t = task(bundleID: "com.apple.Terminal", app: "Terminal")
        #expect(!BenchValidation.problems(suite([t]), policy: policy).isEmpty)
        let byName = task(check: BenchCheck(kind: .manual, instructions: "x"), bundleID: nil, app: "系统设置")
        #expect(!BenchValidation.problems(suite([byName]), policy: policy).isEmpty)
    }

    @Test func checksNeedTheirFields() {
        let cases: [BenchCheck] = [
            BenchCheck(kind: .screen),
            BenchCheck(kind: .screen, regex: "(unclosed"),
            BenchCheck(kind: .file),
            BenchCheck(kind: .manual),
        ]
        for c in cases {
            #expect(!BenchValidation.problems(suite([task(check: c)]), policy: policy).isEmpty)
        }
        #expect(!BenchValidation.problems(suite([task(bundleID: nil)]), policy: policy).isEmpty)
    }

    @Test(arguments: ["../x", "/etc/hosts", "~/x", "a/../b", "a//b", "", "./a"])
    func rejectsPathsOutsideTheBenchFolder(path: String) {
        #expect(!BenchValidation.isSafeRelativePath(path))
        let t = task(check: BenchCheck(kind: .file, paths: [path]))
        #expect(!BenchValidation.problems(suite([t]), policy: policy).isEmpty)
    }

    @Test func acceptsPlainRelativePaths() {
        #expect(BenchValidation.isSafeRelativePath("hello.txt"))
        #expect(BenchValidation.isSafeRelativePath("folder-1/notes.txt"))
    }

    @Test func rejectsSetupFilesOutsideTheFolder() {
        var t = task()
        t.setup = BenchSetup(note: nil, files: [BenchSetupFile(name: "../evil.txt", kind: .text, text: "x")])
        #expect(!BenchValidation.problems(suite([t]), policy: policy).isEmpty)
    }

    @Test func placeholdersAreFilledIn() {
        let vars = BenchVars(run: "12211530", num1: 123, num2: 456)
        #expect(vars.apply("DeepDive 测试 {run}") == "DeepDive 测试 12211530")
        #expect(vars.apply("{num1} × {num2} = {num1*num2}; {num1+num2}") == "123 × 456 = 56088; 579")
        var t = task(text: "note {run}", check: BenchCheck(kind: .file, contains: ["{run}"], paths: ["f-{run}.txt"]))
        t.setup = BenchSetup(note: "n {run}", files: [BenchSetupFile(name: "s-{run}.txt", kind: .text, text: "{num1}")])
        let applied = vars.apply(t)
        #expect(applied.task == "note 12211530")
        #expect(applied.check.paths == ["f-12211530.txt"])
        #expect(applied.check.contains == ["12211530"])
        #expect(applied.setup?.files?.first?.name == "s-12211530.txt")
        #expect(applied.setup?.files?.first?.text == "123")
        #expect(applied.setup?.note == "n 12211530")
    }

    @Test func randomVarsAreThreeDigitNumbers() {
        let v = BenchVars.random()
        #expect((100...999).contains(v.num1) && (100...999).contains(v.num2))
        #expect(v.run.count == 8)
    }
}

@Suite("Benchmark checks")
struct BenchCheckTests {
    let snapshot = """
        App: Notes
        Window: DeepDive 测试 12211530
        [3] AXTextArea "DeepDive 测试 12211530\\n这是一条基准测试备忘录"
        [4] AXStaticText "Result 56,088"
        """

    private func noFiles(_: String) -> String?? { nil }

    @Test func screenContainsEveryString() {
        let pass = BenchCheck(kind: .screen, contains: ["DeepDive 测试 12211530", "基准测试备忘录"])
        #expect(BenchEvaluation.evaluate(pass, screen: snapshot, readFile: noFiles, confirmations: 0) == .pass)
        let fail = BenchCheck(kind: .screen, contains: ["DeepDive 测试 12211530", "eggs"])
        #expect(BenchEvaluation.evaluate(fail, screen: snapshot, readFile: noFiles, confirmations: 0) == .fail)
    }

    @Test func screenMatchIgnoresCase() {
        #expect(BenchEvaluation.screenPasses(BenchCheck(kind: .screen, contains: ["deepdive"]), screen: snapshot))
    }

    @Test func numbersMatchWithOrWithoutThousandsSeparators() {
        #expect(BenchEvaluation.screenPasses(BenchCheck(kind: .screen, contains: ["56088"]), screen: snapshot))
        #expect(BenchEvaluation.screenPasses(BenchCheck(kind: .screen, contains: ["56,088"]), screen: snapshot))
        #expect(BenchEvaluation.screenPasses(BenchCheck(kind: .screen, contains: ["1234567"]), screen: "= 1\u{202F}234\u{202F}567"))
        #expect(!BenchEvaluation.screenPasses(BenchCheck(kind: .screen, contains: ["56089"]), screen: snapshot))
    }

    @Test func screenRegex() {
        #expect(BenchEvaluation.screenPasses(BenchCheck(kind: .screen, regex: "测试 \\d{8}"), screen: snapshot))
        #expect(!BenchEvaluation.screenPasses(BenchCheck(kind: .screen, contains: ["Notes"], regex: "Safari|Mail"), screen: snapshot))
    }

    @Test func unreadableScreenFails() {
        // A blocked or unreadable screen never passes.
        #expect(BenchEvaluation.evaluate(BenchCheck(kind: .screen, contains: ["x"]), screen: nil, readFile: noFiles, confirmations: 0) == .fail)
    }

    @Test func fileChecks() {
        let files: [String: String?] = ["a.txt": "Hello 追加 1", "folder": String?.none]
        let read: (String) -> String?? = { files[$0] }
        #expect(BenchEvaluation.evaluate(BenchCheck(kind: .file, paths: ["b.txt", "a.txt"]), screen: nil, readFile: read, confirmations: 0) == .pass)
        #expect(BenchEvaluation.evaluate(BenchCheck(kind: .file, paths: ["folder"]), screen: nil, readFile: read, confirmations: 0) == .pass)
        #expect(BenchEvaluation.evaluate(BenchCheck(kind: .file, paths: ["missing"]), screen: nil, readFile: read, confirmations: 0) == .fail)
        #expect(BenchEvaluation.evaluate(BenchCheck(kind: .file, contains: ["追加 1"], paths: ["a.txt"]), screen: nil, readFile: read, confirmations: 0) == .pass)
        #expect(BenchEvaluation.evaluate(BenchCheck(kind: .file, contains: ["追加 2"], paths: ["a.txt"]), screen: nil, readFile: read, confirmations: 0) == .fail)
        // A folder has no text to search.
        #expect(BenchEvaluation.evaluate(BenchCheck(kind: .file, contains: ["x"], paths: ["folder"]), screen: nil, readFile: read, confirmations: 0) == .fail)
    }

    @Test func confirmationAndManualChecks() {
        let c = BenchCheck(kind: .confirmation)
        #expect(BenchEvaluation.evaluate(c, screen: nil, readFile: noFiles, confirmations: 1) == .pass)
        #expect(BenchEvaluation.evaluate(c, screen: nil, readFile: noFiles, confirmations: 0) == .fail)
        #expect(BenchEvaluation.evaluate(BenchCheck(kind: .manual, instructions: "x"), screen: snapshot, readFile: noFiles, confirmations: 0) == .manual)
    }

    @Test func modelSummaryIsNotPartOfTheCheck() {
        // The evaluation has no input for the model's own words: only the screen, files and confirmations.
        let check = BenchCheck(kind: .screen, contains: ["DeepDive 测试 99999999"])
        #expect(BenchEvaluation.evaluate(check, screen: snapshot, readFile: noFiles, confirmations: 0) == .fail)
    }
}

@Suite("Benchmark results")
struct BenchResultTests {
    static func result(_ id: String, _ status: BenchStatus, steps: Int, seconds: Double) -> BenchResult {
        BenchResult(id: id, app: "Notes", check: .screen, status: status, outcome: "finished", steps: steps, modelCalls: steps + 1,
                    seconds: seconds, promptTokens: 1000, completionTokens: 50, confirmations: 0, maxSteps: 15)
    }

    static let run = BenchRun(
        deepdiveVersion: "0.1.0", model: "deepseek-flash", providerHost: "api.deepseek.com", macOS: "15.2.0", chip: "Apple M2",
        taskFile: "tasks.json", taskFileSHA256: "0123456789abcdef", startedAt: Date(timeIntervalSince1970: 1_800_000_000),
        finishedAt: Date(timeIntervalSince1970: 1_800_000_600),
        results: [
            result("a", .pass, steps: 4, seconds: 10), result("b", .fail, steps: 8, seconds: 30),
            result("c", .pass, steps: 6, seconds: 20), result("d", .manual, steps: 2, seconds: 5),
            result("e", .notRun, steps: 0, seconds: 0),
        ])

    static func keys(_ value: Any) -> Set<String> {
        if let d = value as? [String: Any] { return Set(d.keys).union(d.values.flatMap { keys($0) }) }
        if let a = value as? [Any] { return a.reduce(into: Set<String>()) { $0.formUnion(keys($1)) } }
        return []
    }

    @Test func serializationHoldsOnlyCountsAndIDs() throws {
        let data = try BenchRun.encoder.encode(Self.run)
        let json = try JSONSerialization.jsonObject(with: data)
        let allowed: Set<String> = [
            "schema", "deepdiveVersion", "model", "providerHost", "macOS", "chip", "taskFile", "taskFileSHA256",
            "startedAt", "finishedAt", "results", "id", "app", "check", "status", "outcome", "steps", "modelCalls",
            "seconds", "promptTokens", "completionTokens", "confirmations", "maxSteps",
        ]
        #expect(Self.keys(json).subtracting(allowed).isEmpty)
        let text = String(decoding: data, as: UTF8.self).lowercased()
        for forbidden in ["\"task\"", "summary", "\"screen\" :", "\"text\"", "apikey", "api_key", "baseurl", "typed", "content"] {
            #expect(!text.contains(forbidden), "\(forbidden)")
        }
        #expect(!text.contains("https://"))
    }

    @Test func roundTrips() throws {
        let data = try BenchRun.encoder.encode(Self.run)
        #expect(try BenchRun.decoder.decode(BenchRun.self, from: data) == Self.run)
    }

    @Test func summary() {
        let s = BenchSummary(Self.run.results)
        #expect(s.total == 5 && s.passed == 2 && s.failed == 1 && s.manual == 1 && s.notRun == 1)
        #expect(s.successRate == 2.0 / 3.0)
        #expect(s.medianSteps == 5)  // 2, 4, 6, 8 (not-run excluded)
        #expect(s.medianSeconds == 15)
        #expect(BenchSummary([]).successRate == nil)
        #expect(BenchSummary.median([3, 1, 2]) == 2)
    }

    @Test func markdownTable() {
        let md = BenchReport.markdown(Self.run)
        #expect(md.contains("**Success rate: 67%**"))
        #expect(md.contains("| a | Notes | pass | 4 | 5 | 10.0s | 1000/50 |"))
        #expect(md.contains("deepseek-flash @ api.deepseek.com"))
    }

    @Test func usageMeterCountsCallsToolsAndTokens() {
        let meter = UsageMeter()
        #expect(meter.promptTokens == nil)
        meter.record(reply: [
            "role": "assistant", "tool_calls": [["id": "1"], ["id": "2"]],
            "usage": ["prompt_tokens": 1200, "completion_tokens": 40],
        ])
        meter.record(reply: ["role": "assistant", "content": "done"])
        #expect(meter.modelCalls == 2)
        #expect(meter.toolCalls == 2)
        #expect(meter.promptTokens == 1200)
        #expect(meter.completionTokens == 40)
    }
}
