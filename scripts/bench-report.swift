#!/usr/bin/env swift
// Summarizes DeepDive benchmark results for the CHANGELOG. Needs no permissions; it only reads the JSON
// files the app writes to ~/Library/Logs/DeepDive/bench/.
//
//   swift scripts/bench-report.swift RESULT.json [MORE.json ...]   one summary per run, plus a combined line
//   swift scripts/bench-report.swift --compare OLD.json NEW.json    what changed between two runs
//
// The results format is BenchRun in Sources/DeepDive/Benchmark.swift; this script keeps its own copy of
// the few fields it reads so it runs on its own.

import Foundation

struct Result: Decodable {
    var id: String
    var app: String
    var status: String
    var steps: Int
    var modelCalls: Int
    var seconds: Double
    var promptTokens: Int?
    var completionTokens: Int?
}

struct Run: Decodable {
    var deepdiveVersion: String
    var model: String
    var providerHost: String
    var macOS: String
    var chip: String?
    var taskFile: String
    var taskFileSHA256: String
    var startedAt: Date
    var results: [Result]
}

struct Summary {
    var passed = 0, decided = 0, manual = 0, notFinished = 0, total = 0
    var medianSteps: Double?, medianSeconds: Double?, tokens: Int?

    init(_ results: [Result]) {
        total = results.count
        passed = results.filter { $0.status == "pass" }.count
        decided = results.filter { ["pass", "fail", "error"].contains($0.status) }.count
        manual = results.filter { $0.status == "manual" }.count
        notFinished = results.filter { ["stopped", "notRun"].contains($0.status) }.count
        let ran = results.filter { $0.status != "notRun" }
        medianSteps = median(ran.map { Double($0.steps) })
        medianSeconds = median(ran.map(\.seconds))
        let withTokens = ran.compactMap { r in r.promptTokens.map { $0 + (r.completionTokens ?? 0) } }
        tokens = withTokens.isEmpty ? nil : withTokens.reduce(0, +)
    }

    var rate: Double? { decided > 0 ? Double(passed) / Double(decided) : nil }
}

func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let s = values.sorted()
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}

func pct(_ v: Double?) -> String { v.map { String(format: "%.0f%%", $0 * 100) } ?? "–" }
func num(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "–" }

func load(_ path: String) -> Run {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    do {
        return try decoder.decode(Run.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    } catch {
        FileHandle.standardError.write(Data("Can't read \(path): \(error)\n".utf8))
        exit(1)
    }
}

func day(_ date: Date) -> String {
    ISO8601DateFormatter.string(from: date, timeZone: .current, formatOptions: [.withFullDate])
}

func line(_ run: Run) -> String {
    let s = Summary(run.results)
    return "- \(run.model) @ \(run.providerHost), macOS \(run.macOS)\(run.chip.map { ", \($0)" } ?? ""), \(day(run.startedAt)): "
        + "**\(pct(s.rate))** (\(s.passed)/\(s.decided)), median \(num(s.medianSteps)) steps and \(num(s.medianSeconds))s per task"
        + (s.manual > 0 ? ", \(s.manual) unchecked" : "") + (s.notFinished > 0 ? ", \(s.notFinished) stopped or not run" : "")
}

func report(_ paths: [String]) {
    let runs = paths.map(load)
    let total = runs.first.map { $0.results.count } ?? 0
    print("Benchmark (\(total) tasks, \(runs.first?.taskFile ?? "") \(runs.first?.taskFileSHA256 ?? "")), DeepDive \(runs.first?.deepdiveVersion ?? ""):")
    print("")
    for run in runs { print(line(run)) }
    if Set(runs.map(\.taskFileSHA256)).count > 1 {
        print("\n(Note: these runs used different task files; their rates are not directly comparable.)")
    }
    if runs.count > 1 {
        let all = Summary(runs.flatMap(\.results))
        print("- All runs together: **\(pct(all.rate))** (\(all.passed)/\(all.decided)), median \(num(all.medianSteps)) steps and \(num(all.medianSeconds))s")
    }
    // Per-app breakdown over all runs, for spotting weak apps.
    var byApp: [String: [Result]] = [:]
    for r in runs.flatMap(\.results) { byApp[r.app, default: []].append(r) }
    print("\n| App | Passed | Median steps | Median time |\n|---|---:|---:|---:|")
    for app in byApp.keys.sorted() {
        let s = Summary(byApp[app]!)
        print("| \(app) | \(s.passed)/\(s.decided) | \(num(s.medianSteps)) | \(num(s.medianSeconds))s |")
    }
}

func compare(_ oldPath: String, _ newPath: String) {
    let old = load(oldPath), new = load(newPath)
    let a = Summary(old.results), b = Summary(new.results)
    print("Benchmark: \(old.deepdiveVersion) (\(old.model), \(day(old.startedAt))) → \(new.deepdiveVersion) (\(new.model), \(day(new.startedAt)))")
    if old.taskFileSHA256 != new.taskFileSHA256 { print("(Note: the task files differ; only tasks present in both are compared below.)") }
    print("")
    print("| | Before | After |\n|---|---:|---:|")
    print("| Success rate | \(pct(a.rate)) (\(a.passed)/\(a.decided)) | \(pct(b.rate)) (\(b.passed)/\(b.decided)) |")
    print("| Median steps | \(num(a.medianSteps)) | \(num(b.medianSteps)) |")
    print("| Median time | \(num(a.medianSeconds))s | \(num(b.medianSeconds))s |")
    if a.tokens != nil || b.tokens != nil {
        print("| Tokens in all | \(a.tokens.map(String.init) ?? "–") | \(b.tokens.map(String.init) ?? "–") |")
    }
    let before = Dictionary(old.results.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    var changed: [String] = []
    for r in new.results {
        guard let o = before[r.id], o.status != r.status else { continue }
        changed.append("| \(r.id) | \(o.status) | \(r.status) | \(o.steps) → \(r.steps) |")
    }
    if changed.isEmpty {
        print("\nNo task changed its result.")
    } else {
        print("\n| Task | Before | After | Steps |\n|---|---|---|---|")
        changed.forEach { print($0) }
    }
}

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "--compare", args.count == 3 {
    compare(args[1], args[2])
} else if !args.isEmpty, !args.contains(where: { $0.hasPrefix("-") }) {
    report(args)
} else {
    print("""
    usage: swift scripts/bench-report.swift RESULT.json [MORE.json ...]
           swift scripts/bench-report.swift --compare OLD.json NEW.json
    Results are in ~/Library/Logs/DeepDive/bench/.
    """)
    exit(args.isEmpty ? 0 : 1)
}
