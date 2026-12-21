import Foundation
import Testing

@testable import deepdive

// Context compaction over synthetic conversations shaped like the agent loop builds them.

private let fakeImage = "data:image/png;base64," + String(repeating: "A", count: 40_000)

/// A screen snapshot of roughly `chars` characters, a quarter of them Chinese.
private func screenText(step: Int, chars: Int = 3_000) -> String {
    var s = "App: Notes — window \"Step \(step)\"\n"
    var id = 0
    while s.count < chars {
        id += 1
        s += "[\(id)] AXButton \"Button \(id)\"\n[\(id + 1000)] AXStaticText \"第\(id)行的说明文字\"\n"
    }
    return s
}

/// Builds a conversation the way Agent.run does: task, screen, then per step an assistant message
/// with tool calls, one tool message per call and a new screen. Every `imageEvery` steps the
/// step takes a screenshot (vision on).
private func conversation(steps: Int, tasks: Int = 1, imageEvery: Int = 0, notes: Bool = true,
                          screenChars: Int = 3_000, reasoningChars: Int = 0, compactWith budget: Int? = nil, totals: UnsafeMutablePointer<Int>? = nil) -> [JSON] {
    var m: [JSON] = [["role": "system", "content": .string(Tools.systemPrompt(vision: imageEvery > 0))]]
    let toolTokens = Context.estimateTokens(tools: Tools.definitions(vision: imageEvery > 0))
    func request() {
        if let budget, let plan = Context.plan(m, fixedTokens: toolTokens, budget: budget) {
            m = plan.messages
        }
        totals?.pointee += Context.estimateTokens(messages: m) + toolTokens
    }
    var callID = 0
    for t in 1...tasks {
        m.append(["role": "user", "content": .string(Agent.taskMessage("任务 \(t)：在备忘录里写一篇很长的笔记", interrupting: t > 1))])
        m = Context.withNewScreen(m, snapshot: screenText(step: 0, chars: screenChars), image: nil, keepLastImage: false)
        var screenshot = false
        for step in 1...steps {
            request()
            let shoot = imageEvery > 0 && step % imageEvery == 0
            var calls: [JSON] = []
            var results: [JSON] = []
            let names = shoot ? ["screenshot"] : ["click", "type_text"]
            for name in names {
                callID += 1
                let id = "call_\(callID)"
                let args = name == "click" ? "{\"element_id\": \(step)}" : name == "type_text" ? "{\"text\": \"第 \(step) 段内容\", \"submit\": false}" : "{}"
                calls.append(["id": .string(id), "type": "function", "function": ["name": .string(name), "arguments": .string(args)]])
                results.append(["role": "tool", "tool_call_id": .string(id), "content": .string(name == "click" ? "Pressed \"Button \(step)\"." : "Typed 8 characters.")])
            }
            let content: JSON = notes ? .string("Progress: done \(step) paragraphs; next paragraph \(step + 1)") : .null
            var reply: JSON = ["role": "assistant", "content": content, "tool_calls": .array(calls)]
            if reasoningChars > 0, var o = reply.object {
                o["reasoning_content"] = .string(String(repeating: "思考 reasoning ", count: reasoningChars / 12))
                reply = .object(o)
            }
            m.append(reply)
            m += results
            if shoot { screenshot = true }
            m = Context.withNewScreen(m, snapshot: screenText(step: step, chars: screenChars), image: shoot ? fakeImage : nil, keepLastImage: screenshot)
        }
        // finish
        request()
        callID += 1
        m.append(["role": "assistant", "content": .null, "tool_calls": [["id": .string("call_\(callID)"), "type": "function", "function": ["name": "finish", "arguments": "{\"summary\": \"写好了\"}"]]]])
        m.append(["role": "tool", "tool_call_id": .string("call_\(callID)"), "content": "Done."])
    }
    return m
}

private func images(_ m: [JSON]) -> Int {
    m.reduce(0) { $0 + ($1["content"]?.array?.filter { $0["type"]?.string == "image_url" }.count ?? 0) }
}

@Suite("Context: budget setting")
struct ContextBudgetTests {
    @Test func defaultWhenMissingOrInvalid() {
        #expect(Context.budget(from: [:]) == 64_000)
        #expect(Context.budget(from: ["DEEPDIVE_CONTEXT_TOKENS": ""]) == 64_000)
        #expect(Context.budget(from: ["DEEPDIVE_CONTEXT_TOKENS": "lots"]) == 64_000)
        #expect(Context.budget(from: ["DEEPDIVE_CONTEXT_TOKENS": "-5"]) == 64_000)
        #expect(Context.budget(from: ["DEEPDIVE_CONTEXT_TOKENS": "0"]) == 64_000)
    }

    @Test func parsesNumbersAndK() {
        #expect(Context.budget(from: ["DEEPDIVE_CONTEXT_TOKENS": "32000"]) == 32_000)
        #expect(Context.budget(from: ["DEEPDIVE_CONTEXT_TOKENS": " 128k "]) == 128_000)
        #expect(Context.budget(from: ["DEEPDIVE_CONTEXT_TOKENS": "100_000"]) == 100_000)
        #expect(Context.budget(from: ["DEEPDIVE_CONTEXT_TOKENS": "16K"]) == 16_000)
    }

    @Test func clamped() {
        #expect(Context.budget(from: ["DEEPDIVE_CONTEXT_TOKENS": "100"]) == Context.minBudget)
        #expect(Context.budget(from: ["DEEPDIVE_CONTEXT_TOKENS": "999999999999k"]) == Context.maxBudget)
    }

    @Test func olderPrefixWorksThroughNormalization() {
        #expect(Context.budget(from: LLMConfig.normalized(["DEEPSEEK_CONTEXT_TOKENS": "20000"])) == 20_000)
    }
}

@Suite("Context: token estimate")
struct TokenEstimateTests {
    @Test func asciiAndCJK() {
        #expect(Context.estimateTokens("") == 0)
        #expect(Context.estimateTokens(String(repeating: "a", count: 100)) == 30)
        #expect(Context.estimateTokens(String(repeating: "中", count: 100)) == 60)
        #expect(Context.estimateTokens("ab中") == 2)  // 0.6 + 0.6 rounded up
    }

    @Test func imagesCountAsFixedCostNotBase64Length() {
        let m: JSON = ["role": "user", "content": [["type": "text", "text": "hi"], ["type": "image_url", "image_url": ["url": .string(fakeImage)]]]]
        let t = Context.estimateTokens(message: m)
        #expect(t >= Context.imageTokens && t < Context.imageTokens + 20)
    }

    @Test func toolCallsAndReasoningCount() {
        let m: JSON = ["role": "assistant", "content": .null, "reasoning_content": .string(String(repeating: "x", count: 1000)),
                       "tool_calls": [["id": "c1", "type": "function", "function": ["name": "click", "arguments": "{\"element_id\": 3}"]]]]
        #expect(Context.estimateTokens(message: m) > 300)
    }

    @Test func usageIsOptional() {
        #expect(TokenUsage(nil) == nil)
        #expect(TokenUsage(["total_tokens": 5]) == nil)
        #expect(TokenUsage(["prompt_tokens": 1200, "completion_tokens": 30]) == TokenUsage(prompt: 1200, completion: 30))
        #expect(TokenUsage(["prompt_tokens": 1200]) == TokenUsage(prompt: 1200, completion: 0))
    }

    @Test func meterCalibratesWithinLimits() {
        var meter = TokenMeter()
        #expect(meter.calibrated(1000) == 1000)
        meter.calibrate(estimated: 1000, actual: 1500)
        #expect(meter.calibrated(1000) == 1500)
        meter.calibrate(estimated: 1000, actual: 100_000)
        #expect(meter.calibrated(1000) == 3000)
        meter.calibrate(estimated: 0, actual: 5)
        #expect(meter.calibrated(1000) == 3000)
    }
}

@Suite("Context: pairing validator")
struct PairingTests {
    private func call(_ id: String) -> JSON { ["id": .string(id), "type": "function", "function": ["name": "wait", "arguments": "{}"]] }
    private func result(_ id: String) -> JSON { ["role": "tool", "tool_call_id": .string(id), "content": "ok"] }

    @Test func validConversations() {
        #expect(Context.pairingProblem(in: []) == nil)
        #expect(Context.pairingProblem(in: conversation(steps: 10)) == nil)
        let m: [JSON] = [["role": "system", "content": "s"], ["role": "assistant", "content": .null, "tool_calls": [call("a"), call("b")]], result("b"), result("a"), ["role": "assistant", "content": "done"]]
        #expect(Context.pairingProblem(in: m) == nil)
    }

    @Test func missingResult() {
        let m: [JSON] = [["role": "assistant", "content": .null, "tool_calls": [call("a"), call("b")]], result("a"), ["role": "user", "content": "x"]]
        #expect(Context.pairingProblem(in: m) != nil)
    }

    @Test func orphanResult() {
        #expect(Context.pairingProblem(in: [["role": "user", "content": "x"], result("a")]) != nil)
        // A result separated from its call by another message is also rejected.
        let m: [JSON] = [["role": "assistant", "content": .null, "tool_calls": [call("a")]], ["role": "user", "content": "x"], result("a")]
        #expect(Context.pairingProblem(in: m) != nil)
    }

    @Test func wrongOrDuplicateIds() {
        #expect(Context.pairingProblem(in: [["role": "assistant", "content": .null, "tool_calls": [call("a")]], result("z")]) != nil)
        #expect(Context.pairingProblem(in: [["role": "assistant", "content": .null, "tool_calls": [call("a"), call("a")]], result("a"), result("a")]) != nil)
    }

    @Test func compactionNeverBreaksPairing() {
        let m = conversation(steps: 40, tasks: 2, imageEvery: 7)
        for keep in 0...12 {
            #expect(Context.pairingProblem(in: Context.compact(m, keepSteps: keep)) == nil, "keepSteps \(keep)")
        }
    }
}

@Suite("Context: screens and images")
struct ScreenTests {
    @Test func onlyLatestScreenIsFull() {
        let m = conversation(steps: 5)
        #expect(m.filter { Context.kind(of: $0) == .screen }.count == 1)
        #expect(m.filter { Context.kind(of: $0) == .oldScreen }.count == 5)
    }

    @Test func keepsOnlyTheLastImageWithVision() {
        // Screenshots at steps 3, 6, 9; steps 10 and 11 add text-only screens.
        let m = conversation(steps: 11, imageEvery: 3)
        #expect(images(m) == 1)
        let holder = m.lastIndex(where: Context.hasImage)!
        #expect(Context.leadingText(m[holder]) == Context.screenPlaceholderWithImage)
        // Older screenshots leave no base64 behind.
        let older = m[..<holder].filter { (try? JSONEncoder().encode($0)).map { $0.count > 10_000 } ?? false }
        #expect(older.isEmpty)
    }

    @Test func newScreenshotReplacesOlderOne() {
        var m: [JSON] = [["role": "system", "content": "s"]]
        m = Context.withNewScreen(m, snapshot: "a", image: fakeImage, keepLastImage: true)
        m = Context.withNewScreen(m, snapshot: "b", image: fakeImage, keepLastImage: true)
        #expect(images(m) == 1)
        #expect(Context.hasImage(m.last!))
    }

    @Test func imagesDroppedWithoutVisionOrAtNewTask() {
        var m: [JSON] = [["role": "system", "content": "s"]]
        m = Context.withNewScreen(m, snapshot: "a", image: fakeImage, keepLastImage: true)
        m = Context.withNewScreen(m, snapshot: "b", image: nil, keepLastImage: false)
        #expect(images(m) == 0)
        #expect(Context.kind(of: m[1]) == .oldScreen)
    }

    @Test func dropImagesUsesPlaceholder() {
        let m: JSON = ["role": "user", "content": [["type": "text", "text": "x"], ["type": "image_url", "image_url": ["url": "data:"]]]]
        let d = Context.dropImages(m)
        #expect(!Context.hasImage(d))
        #expect(d["content"]?.array?.last?["text"]?.string == Context.imagePlaceholder)
    }
}

@Suite("Context: compaction")
struct CompactionTests {
    @Test func keepsSystemTasksLatestScreenAndRecentSteps() {
        let m = conversation(steps: 30, tasks: 2, imageEvery: 4)
        let c = Context.compact(m, keepSteps: 4)
        #expect(c[0] == m[0])
        #expect(c.filter { Context.kind(of: $0) == .task } == m.filter { Context.kind(of: $0) == .task })
        #expect(c.last == m.last)
        #expect(c.filter { Context.kind(of: $0) == .assistant }.count == 4)
        // The tail is untouched.
        let tail = Array(m.suffix(from: m.indices.filter { Context.kind(of: m[$0]) == .assistant }.suffix(4).first!))
        #expect(Array(c.suffix(tail.count)) == tail)
        #expect(Context.pairingProblem(in: c) == nil)
        #expect(c.count < m.count / 4)
    }

    @Test func latestScreenAndImageArePinned() {
        let m = conversation(steps: 12, imageEvery: 5)  // screenshot at step 10, text screens at 11, 12
        let latestScreen = m.last { Context.kind(of: $0) == .screen }
        let c = Context.compact(m, keepSteps: 0)
        #expect(c.contains(latestScreen!))
        #expect(images(c) == 1)
        #expect(Context.pairingProblem(in: c) == nil)
    }

    @Test func progressMessageSummarisesDroppedSteps() {
        let m = conversation(steps: 20)
        let c = Context.compact(m, keepSteps: 2)
        let progress = c.filter { Context.kind(of: $0) == .progress }
        #expect(progress.count == 1)
        let text = Context.leadingText(progress[0])
        // The latest note among the dropped steps: step 18 (steps 19, 20 and finish... finish is kept).
        #expect(text.contains("Note: done 18 paragraphs; next paragraph 19") || text.contains("Note: done 19 paragraphs"))
        #expect(text.contains("- click element_id=1 → \"Pressed \"Button 1\".\""))
        #expect(text.contains("type_text text=\"第 1 段内容\""))
        #expect(!text.contains("Current screen:"))
    }

    @Test func idempotent() {
        let m = conversation(steps: 25, tasks: 3, imageEvery: 6)
        for keep in [0, 1, 4, 8] {
            let once = Context.compact(m, keepSteps: keep)
            #expect(Context.compact(once, keepSteps: keep) == once, "keepSteps \(keep)")
        }
    }

    @Test func compactingAgainMergesEarlierProgress() {
        let m = conversation(steps: 30)
        let first = Context.compact(m, keepSteps: 8)
        let second = Context.compact(first, keepSteps: 2)
        let progress = second.filter { Context.kind(of: $0) == .progress }
        #expect(progress.count == 1)
        let text = Context.leadingText(progress[0])
        #expect(text.contains("Pressed \"Button 1\"") || text.contains("older actions not listed"))
        #expect(text.contains("Button 25"))
        #expect(Context.pairingProblem(in: second) == nil)
    }

    @Test func actionListIsCapped() {
        let m = conversation(steps: 40)
        let text = Context.leadingText(Context.compact(m, keepSteps: 1).first { Context.kind(of: $0) == .progress }!)
        #expect(text.split(separator: "\n").filter { $0.hasPrefix("- ") }.count == Context.maxActionLines + 1)
        #expect(text.contains("older actions not listed"))
    }

    @Test func nothingToCompact() {
        let m = conversation(steps: 3)
        #expect(Context.compact(m, keepSteps: 8) == m)
        #expect(Context.plan(m, fixedTokens: 1000, budget: 64_000) == nil)
    }

    @Test func progressNoteParsing() {
        #expect(Context.progressNote(in: "Progress: done A; next B\nclicking") == "done A; next B")
        #expect(Context.progressNote(in: "<think>Progress: hidden</think>进度：已打开备忘录") == "已打开备忘录")
        #expect(Context.progressNote(in: "no note") == nil)
        #expect(Context.progressNote(in: "Progress:") == nil)
    }

    @Test func untrustedArgsAreShortened() {
        #expect(Context.shortArgs("{\"text\": \"\(String(repeating: "x", count: 100))\", \"risky\": false}") == "text=\"\(String(repeating: "x", count: 40))…\"")
        #expect(Context.shortArgs("{\"element_id\": 4, \"double\": true}") == "double element_id=4")
        #expect(Context.shortArgs("not json") == "not json")
    }
}

@Suite("Context: budget planning")
struct PlanTests {
    @Test func respectsBudget() {
        let m = conversation(steps: 40, imageEvery: 9)
        let fixed = Context.estimateTokens(tools: Tools.definitions(vision: true))
        let budget = 8_000
        let plan = Context.plan(m, fixedTokens: fixed, budget: budget)
        #expect(plan != nil)
        if let plan {
            #expect(Double(plan.after) <= Double(budget) * Context.compactAt)
            #expect(plan.after == Context.estimateTokens(messages: plan.messages) + fixed)
            #expect(Context.pairingProblem(in: plan.messages) == nil)
        }
    }

    @Test func compactsLongSessionsByMessageCount() {
        let m = conversation(steps: 40, tasks: 3)  // ~400 messages, small screens keep tokens under budget
        #expect(m.count > Context.compactAtMessages)
        let plan = Context.plan(m, fixedTokens: 0, budget: Context.maxBudget)
        #expect(plan != nil)
        #expect((plan?.messages.count ?? .max) <= Context.compactAtMessages)
    }

    @Test func calibratedMeterTriggersEarlier() {
        let m = conversation(steps: 20)
        let raw = Context.estimateTokens(messages: m)
        let budget = Int(Double(raw) / Context.compactAt) + 100
        #expect(Context.plan(m, fixedTokens: 0, budget: budget) == nil)
        var meter = TokenMeter()
        meter.calibrate(estimated: 1000, actual: 1300)
        #expect(Context.plan(m, fixedTokens: 0, budget: budget, meter: meter) != nil)
    }

    /// Prints the token use of synthetic long tasks with and without compaction (see the PR report).
    @Test func tokenUseReport() {
        var lines: [String] = []
        let cases: [(String, Int, Int, Int, Int, Int)] = [
            ("40 steps, 3k-char screens", 40, 1, 0, 3_000, 0),
            ("40 steps, 12k-char screens, screenshot every 5", 40, 1, 5, 12_000, 0),
            ("40 steps, 12k-char screens, 2k chars of reasoning per step", 40, 1, 0, 12_000, 2_000),
            ("5 tasks x 30 steps, 3k-char screens", 30, 5, 0, 3_000, 0),
        ]
        for (label, steps, tasks, imageEvery, screenChars, reasoning) in cases {
            var baseline = 0
            var peak = 0
            let full = conversation(steps: steps, tasks: tasks, imageEvery: imageEvery, screenChars: screenChars, reasoningChars: reasoning, totals: &baseline)
            peak = Context.estimateTokens(messages: full)
            var row = "\(label): no compaction: last request \(peak), sum over all requests \(baseline)"
            for budget in [64_000, 32_000, 16_000] {
                var total = 0
                let c = conversation(steps: steps, tasks: tasks, imageEvery: imageEvery, screenChars: screenChars, reasoningChars: reasoning, compactWith: budget, totals: &total)
                #expect(Context.pairingProblem(in: c) == nil)
                #expect(total <= baseline)
                row += "\n    budget \(budget): final \(Context.estimateTokens(messages: c)) / total \(total)"
            }
            lines.append(row)
        }
        print(lines.joined(separator: "\n"))
    }
}

@Suite("Compaction summary hygiene")
struct CompactionHygieneTests {
    @Test func summaryIsRedacted() {
        let run: [JSON] = [
            ["role": "assistant", "content": "Progress: done reading; next typing", "tool_calls": [
                ["id": "c1", "type": "function", "function": ["name": "click", "arguments": "{\"element_id\":3}"]],
            ]],
            ["role": "tool", "tool_call_id": "c1", "content": "Clicked Text \"token sk-abcdefghijklmnopqrstuvwxyz0123456789\""],
        ]
        let text = Context.progressMessage(from: run)?["content"]?.string ?? ""
        #expect(!text.contains("sk-abcdefghijklmnopqrstuvwxyz0123456789"))
        #expect(text.contains("click"))
    }
}
