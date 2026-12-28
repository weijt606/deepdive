import Foundation

/// One step of a saved skill (#22): what was done, by role and label, never by position or element id.
struct SkillStep: Codable, Equatable {
    enum Action: String, Codable {
        case openApp = "open_app", openURL = "open_url", click, typeText = "type_text", pressKeys = "press_keys", scroll
        /// Something that is not stored (it depended on screen content): the model does this part.
        case model
    }

    var action: Action
    /// Bundle id of the app in front, and the pages (hosts) its window showed.
    var app: String?
    var pages: [String]?
    /// The element acted on.
    var role: String?
    var label: String?
    /// Role of the focused element, for typing and plain keys that go to whatever has focus.
    var focusedRole: String?
    /// App name, web address, keys or scroll direction, depending on the action.
    var value: String?
    /// Name of the parameter that is typed. The text itself is never stored.
    var parameter: String?
    var double: Bool?
    var replace: Bool?
    var submit: Bool?
    var amount: Int?
    /// It needed your confirmation when it was recorded, so it always asks again.
    var confirm = false

    static let handOff = SkillStep(action: .model)

    /// One line for lists; `english` is for the model.
    func title(english: Bool = false) -> String {
        func t(_ en: String, _ zh: String) -> String { english ? en : L(en, zh) }
        let shortRole = (role ?? "").replacingOccurrences(of: "AX", with: "")
        let name = label.flatMap { $0.isEmpty ? nil : "\(shortRole) “\($0)”" } ?? shortRole
        let v = value ?? ""
        switch action {
        case .openApp: return t("Open app \(v)", "打开应用 \(v)")
        case .openURL: return t("Open URL \(v)", "打开网址 \(v)")
        case .click: return double == true ? t("Double-click \(name)", "双击 \(name)") : t("Click \(name)", "点击 \(name)")
        case .typeText:
            var s = t("Type {\(parameter ?? "")}", "输入 {\(parameter ?? "")}")
            if role != nil { s += t(" into \(name)", " 到 \(name)") }
            if submit == true { s += t(" and press Return", " 并回车") }
            return s
        case .pressKeys: return t("Press \(v)", "按键 \(v)")
        case .scroll: return t("Scroll \(v)", "滚动 \(v)")
        case .model: return t("The model does this part", "这一步交给模型")
        }
    }
}

/// A task that worked, saved to be run again. Plain JSON without screen content or typed text.
struct Skill: Codable, Equatable, Identifiable {
    static let currentFormat = 1
    static let maxNameLength = 60

    var format = Skill.currentFormat
    var id = UUID()
    var name: String
    /// The original task, with the variable parts as `{parameter}`.
    var task: String
    var parameters: [String]
    var steps: [SkillStep]
    var created: Date

    /// A name as it may be stored: trimmed, without secrets, at most `maxNameLength` long. Nil if nothing is left.
    static func cleanName(_ name: String) -> String? {
        let clean = Policy.redact(name.trimmingCharacters(in: .whitespacesAndNewlines))
        return clean.isEmpty ? nil : String(clean.prefix(maxNameLength))
    }

    /// The task with the parameters filled in. One pass, so a value that contains `{…}` stays as typed.
    /// A parameter without a value keeps its placeholder.
    func filledTask(_ values: [String: String]) -> String {
        var out = "", rest = task[...]
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            rest = rest[open...]
            guard let close = rest.firstIndex(of: "}") else { break }
            let name = String(rest[rest.index(after: open)..<close])
            let value = parameters.contains(name) ? values[name] ?? "" : ""
            out += value.isEmpty ? String(rest[...close]) : value
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }
}

/// What was recorded while a task ran. It holds typed text, so it stays in memory only; `skill(…)` makes the
/// version that may be stored.
struct SkillDraft: Equatable {
    struct Step: Equatable, Identifiable {
        let id: Int
        var step: SkillStep
        var typed: String?
    }

    var task: String
    var steps: [Step] = []

    var isWorthSaving: Bool { steps.contains { $0.step.action != .model } }

    mutating func add(_ step: SkillStep, typed: String? = nil) {
        if step.action == .model, steps.last?.step.action == .model { return }
        steps.append(Step(id: (steps.last?.id ?? 0) + 1, step: step, typed: typed))
    }

    /// The different texts that were typed, in order. Each becomes a parameter.
    var typedTexts: [String] {
        var seen: [String] = []
        for case let text? in steps.map(\.typed) where !seen.contains(text) { seen.append(text) }
        return seen
    }

    static func suggestedNames(_ count: Int) -> [String] {
        let base = L("text", "文字")
        return (0..<count).map { $0 == 0 ? base : "\(base) \($0 + 1)" }
    }

    /// The task with typed texts replaced by their parameter. A single character is left alone: it would
    /// match all over the sentence.
    func template(names: [String: String]) -> String {
        var out = task
        for text in typedTexts.sorted(by: { $0.count > $1.count }) where text.count > 1 {
            guard let name = names[text].map(Self.cleanName), !name.isEmpty else { continue }
            out = out.replacingOccurrences(of: text, with: "{\(name)}")
        }
        return out
    }

    static func cleanName(_ name: String) -> String {
        String(name.filter { !"{}\n".contains($0) }.trimmingCharacters(in: .whitespaces).prefix(40))
    }

    /// `names` maps each typed text to its parameter. A text without a name is not stored either: the model
    /// writes that part again. Returns nil if two texts share a name.
    func skill(name: String, task template: String, names: [String: String], now: Date = Date()) -> Skill? {
        let texts = typedTexts
        let parameters = texts.map { Self.cleanName(names[$0] ?? "") }.filter { !$0.isEmpty }
        guard Set(parameters).count == parameters.count else { return nil }
        var clean = SkillDraft(task: "")
        for s in steps {
            var step = s.step
            if let typed = s.typed {
                let parameter = Self.cleanName(names[typed] ?? "")
                if parameter.isEmpty { step = .handOff } else { step.parameter = parameter }
            }
            clean.add(step)
        }
        guard let title = Skill.cleanName(name), clean.isWorthSaving else { return nil }
        return Skill(name: title,
                     task: String(Policy.redact(template.trimmingCharacters(in: .whitespacesAndNewlines)).prefix(2000)),
                     parameters: parameters, steps: clean.steps.map(\.step), created: now)
    }
}

/// Turns the model's tool calls into skill steps.
enum SkillRecorder {
    /// Controls whose label names a command or a field. Rows, links, text and window titles are content.
    /// Check boxes and disclosure triangles are left out: the same click again could switch them back.
    /// (So are menu items that were checked, see `skillStep`.)
    static let controlRoles: Set<String> = [
        "AXButton", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXRadioButton",
        "AXTextField", "AXTextArea", "AXComboBox", "AXSlider", "AXIncrementor",
    ]
    static let maxLabelLength = 80
    static let passwordField = "AXSecureTextField"

    /// Longer labels, labels with secrets and page tabs are content too.
    static func isStorable(role: String, subrole: String, label: String, menus: [String] = []) -> Bool {
        controlRoles.contains(role) && subrole != "AXTabButton" && label.count <= maxLabelLength
            && Policy.redact(label) == label
            // "Open Recent" lists the user's files.
            && !menus.contains { $0.lowercased().contains("recent") || $0.contains("最近") }
    }

    /// An address with a query, a fragment or a login can carry what was searched or typed.
    static func isStorable(url: String) -> Bool {
        guard let u = URL(string: url.contains("://") ? url : "https://" + url) else { return false }
        return u.query == nil && u.fragment == nil && u.user == nil && Policy.redact(url) == url
    }

    /// Shortcuts and named keys. A plain character is typed text.
    static func isStorable(keys: String) -> Bool {
        let parts = keyParts(keys)
        guard let key = parts.last, !key.isEmpty else { return false }
        return key.count > 1 || hasCommandModifier(keys)
    }

    static func hasCommandModifier(_ keys: String) -> Bool {
        !Set(keyParts(keys).dropLast()).isDisjoint(with: ["cmd", "command", "⌘", "meta", "super", "ctrl", "control", "⌃"])
    }

    private static func keyParts(_ keys: String) -> [String] {
        keys.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

extension Agent {
    /// The steps for a tool call. A filled form is replayed field by field, and each text becomes a parameter.
    func skillSteps(name: String, args: JSON) -> [(step: SkillStep, typed: String?)] {
        guard name == "fill_form" else { return skillStep(name: name, args: args).map { [$0] } ?? [] }
        return (args["fields"]?.array ?? []).compactMap { field in
            var typing = field.object ?? [:]
            typing["replace"] = true
            return skillStep(name: "type_text", args: .object(typing))
        }
    }

    /// The step for a tool call, described from the snapshot it was planned against; nil for calls that
    /// change nothing. Call it before the action runs.
    func skillStep(name: String, args: JSON) -> (step: SkillStep, typed: String?)? {
        var step = SkillStep(action: .model)
        switch name {
        case "wait", "ask_user", "screenshot", "finish":
            return nil
        case "open_app":
            step.action = .openApp
            step.value = args["name"]?.string?.trimmingCharacters(in: .whitespaces)
            return (step, nil)
        case "open_url":
            guard let url = args["url"]?.string?.trimmingCharacters(in: .whitespaces),
                  SkillRecorder.isStorable(url: url) else { return (.handOff, nil) }
            step.action = .openURL
            step.value = url
            return (step, nil)
        default:
            break
        }

        guard let pid = backend.lastPID, let app = backend.app(pid: pid)?.bundleID else { return (.handOff, nil) }
        step.app = app
        step.pages = backend.lastPageKeys.map { $0.sorted() }
        if args["element_id"] != nil {
            guard let el = args["element_id"]?.int.flatMap({ backend.elements[$0] }) else { return (.handOff, nil) }
            let menus = el.role == "AXMenuItem" ? backend.menuItem(el.element).parentTitles : []
            let subrole = backend.summary(of: el.element).subrole
            guard subrole != SkillRecorder.passwordField, !el.isMarked,
                  SkillRecorder.isStorable(role: el.role, subrole: subrole, label: el.label, menus: menus)
            else { return (.handOff, nil) }
            step.role = el.role
            step.label = el.label
        }
        switch name {
        case "click" where step.role != nil:
            step.action = .click
            if args["double"]?.bool == true { step.double = true }
        case "type_text":
            step.action = .typeText
            if step.role == nil {
                guard let focused = backend.focusedElement(pid: pid), focused.subrole != SkillRecorder.passwordField
                else { return (.handOff, nil) }
                step.focusedRole = focused.role
            }
            if args["replace"]?.bool == true { step.replace = true }
            if args["submit"]?.bool == true { step.submit = true }
            return (step, args["text"]?.string ?? "")
        case "press_keys":
            guard let keys = args["keys"]?.string, SkillRecorder.isStorable(keys: keys) else { return (.handOff, nil) }
            step.action = .pressKeys
            step.value = keys
            if !SkillRecorder.hasCommandModifier(keys) { step.focusedRole = backend.focusedElement(pid: pid)?.role }
        case "scroll":
            step.action = .scroll
            step.value = args["direction"]?.string ?? "down"
            step.amount = args["amount"]?.int
        default:
            return (.handOff, nil)
        }
        return (step, nil)
    }
}

/// The saved skills: one readable JSON file each in Application Support/DeepDive/skills, readable only by you.
@MainActor
final class SkillStore: ObservableObject {
    static let defaultFolder = TaskHistory.defaultURL.deletingLastPathComponent().appendingPathComponent("skills")

    @Published private(set) var skills: [Skill] = []
    /// Files that are not skills this version can read. They are left alone.
    @Published private(set) var unreadable = 0
    /// Nil keeps skills in memory only (previews and tests).
    let folder: URL?
    private var files: [UUID: URL] = [:]

    init(folder: URL?) {
        self.folder = folder
        reload()
    }

    func reload() {
        guard let folder else { return }
        var found: [Skill] = [], bad = 0
        files = [:]
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in all.sorted(by: { $0.path < $1.path }) where url.pathExtension == "json" {
            guard let skill = (try? Data(contentsOf: url)).flatMap(Self.decode), files[skill.id] == nil else { bad += 1; continue }
            files[skill.id] = url
            found.append(skill)
        }
        skills = Self.sorted(found)
        unreadable = bad
    }

    func save(_ skill: Skill) -> Bool {
        if let folder {
            let fm = FileManager.default
            // A file that was renamed in the Finder keeps its name; a second one with the same id would hide it.
            let url = files[skill.id] ?? folder.appendingPathComponent(skill.id.uuidString + ".json")
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try Self.encode(skill).write(to: url, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch {
                return false
            }
            files[skill.id] = url
        }
        skills = Self.sorted(skills.filter { $0.id != skill.id } + [skill])
        return true
    }

    /// Returns false if the name is empty or the file cannot be written; the skill then keeps its name.
    func rename(_ skill: Skill, to name: String) -> Bool {
        guard let name = Skill.cleanName(name), var renamed = skills.first(where: { $0.id == skill.id }) else { return false }
        if name == renamed.name { return true }
        renamed.name = name
        return save(renamed)
    }

    func delete(_ skill: Skill) -> Bool {
        if let url = files[skill.id] {
            do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {} catch { return false }
        }
        files[skill.id] = nil
        skills.removeAll { $0.id == skill.id }
        return true
    }

    private static func sorted(_ skills: [Skill]) -> [Skill] {
        skills.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated static func encode(_ skill: Skill) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(skill)
    }

    nonisolated static func decode(_ data: Data) -> Skill? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let skill = try? decoder.decode(Skill.self, from: data), skill.format == Skill.currentFormat else { return nil }
        return skill
    }
}
