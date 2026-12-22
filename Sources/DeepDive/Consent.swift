import AppKit

// Per-app consent (#19): the first time in a task that DeepDive wants to read or operate an app, it asks
// "允许 DeepDive 操作「邮件」吗？" with 不允许 / 允许 8 小时 / 始终允许. The screen is not read, and nothing is
// sent to the model, until the user allows it. The blocklist always wins: blocked apps are never offered.

/// Keys for the app preferences added with consent, history and the menu bar panel.
enum PrefKey {
    /// Ask before operating an app for the first time (default on).
    static let perAppConsent = "perAppConsent"
    /// Apps the user allowed with "Always Allow" (JSON list of `AllowedApp`).
    static let allowedApps = "allowedApps"
    /// Keep a local task history (default on).
    static let historyEnabled = "taskHistoryEnabled"
    /// Hide the Dock icon and run from the menu bar only (default off).
    static let menuBarOnly = "menuBarOnly"
}

/// The user's answer in the consent dialog.
enum ConsentAnswer: Equatable {
    case deny, temporary, always
}

/// What may happen with an app right now.
enum ConsentDecision: Equatable {
    /// On the blocklist: never read, never offered for consent.
    case blocked
    case allowed
    /// The user said no during this task.
    case denied
    /// Not decided yet: ask before reading or operating it.
    case ask

    /// Blocked always wins over a stored approval; then "always" and "8 hours", then this task's "no".
    static func decide(blocked: Bool, enabled: Bool, alwaysAllowed: Bool, allowedForNow: Bool, deniedThisTask: Bool) -> ConsentDecision {
        if blocked { return .blocked }
        if !enabled || alwaysAllowed || allowedForNow { return .allowed }
        if deniedThisTask { return .denied }
        return .ask
    }
}

/// An app DeepDive wants to read or operate.
struct ConsentRequest: Equatable {
    var bundleID: String?
    /// The name shown to the user (localized, such as 邮件).
    var name: String
    var appURL: URL?

    /// Identifies the app in stored approvals: the bundle id, or the name for apps without one.
    var key: String { Self.key(bundleID: bundleID, name: name) }

    static func key(bundleID: String?, name: String?) -> String {
        if let bundleID, !bundleID.isEmpty { return bundleID }
        return "name:" + (name ?? "").lowercased()
    }
}

/// An app the user allowed with "Always Allow".
struct AllowedApp: Codable, Equatable, Identifiable {
    var key: String
    var name: String
    var since: Date
    var id: String { key }
}

/// "Always Allow" decisions, kept in the app preferences on this Mac. Safe to use from any thread.
final class ConsentStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Whether DeepDive asks before operating an app. On unless the user turned it off.
    var enabled: Bool {
        get { defaults.object(forKey: PrefKey.perAppConsent) as? Bool ?? true }
        set { defaults.set(newValue, forKey: PrefKey.perAppConsent) }
    }

    var apps: [AllowedApp] {
        lock.lock()
        defer { lock.unlock() }
        return Self.decode(defaults.data(forKey: PrefKey.allowedApps))
    }

    func isAlwaysAllowed(_ key: String) -> Bool {
        apps.contains { $0.key == key }
    }

    func allow(key: String, name: String, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var list = Self.decode(defaults.data(forKey: PrefKey.allowedApps)).filter { $0.key != key }
        list.append(AllowedApp(key: key, name: name, since: now))
        defaults.set(Self.encode(list), forKey: PrefKey.allowedApps)
    }

    func revoke(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        let list = Self.decode(defaults.data(forKey: PrefKey.allowedApps)).filter { $0.key != key }
        defaults.set(Self.encode(list), forKey: PrefKey.allowedApps)
    }

    func revokeAll() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: PrefKey.allowedApps)
    }

    static func encode(_ apps: [AllowedApp]) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(apps)) ?? Data("[]".utf8)
    }

    /// Unreadable data counts as "nothing allowed": the safe direction.
    static func decode(_ data: Data?) -> [AllowedApp] {
        guard let data else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([AllowedApp].self, from: data)) ?? []
    }
}

/// Consent right now: stored approvals, "Allow for 8 Hours" answers (in memory only, so quitting ends them too)
/// and this task's "Don't Allow" answers.
final class ConsentGate: @unchecked Sendable {
    let store: ConsentStore
    /// Shows the dialog. Returns nil when the task was stopped while it was open (nothing is recorded).
    var ask: (@Sendable (ConsentRequest) async -> ConsentAnswer?)?

    private let lock = NSLock()
    static let temporarySeconds: TimeInterval = 8 * 3600
    /// When each temporary approval ends.
    private var temporary: [String: Date] = [:]
    private let now: @Sendable () -> Date
    private var denied: Set<String> = []

    init(store: ConsentStore, now: @escaping @Sendable () -> Date = { Date() }, ask: (@Sendable (ConsentRequest) async -> ConsentAnswer?)? = nil) {
        self.store = store
        self.now = now
        self.ask = ask
    }

    /// A new task: "Don't Allow" answers from the previous one no longer apply.
    func beginTask() {
        lock.lock()
        denied = []
        lock.unlock()
    }

    /// Whether any "Allow for 8 Hours" answer still counts.
    var hasTemporary: Bool {
        lock.lock()
        defer { lock.unlock() }
        return temporary.values.contains { $0 > now() }
    }

    func forgetTemporary() {
        lock.lock()
        temporary = [:]
        lock.unlock()
    }

    func decision(bundleID: String?, name: String?, policy: Policy) -> ConsentDecision {
        let key = ConsentRequest.key(bundleID: bundleID, name: name)
        let blocked = policy.appBlockReason(bundleID: bundleID, name: name) != nil
        lock.lock()
        let (allowedForNow, deniedNow) = (temporary[key].map { $0 > now() } ?? false, denied.contains(key))
        lock.unlock()
        return .decide(blocked: blocked, enabled: store.enabled, alwaysAllowed: store.isAlwaysAllowed(key),
                       allowedForNow: allowedForNow, deniedThisTask: deniedNow)
    }

    /// Why an app may not be read or operated yet, or nil if it may (blocked apps are the blocklist's job).
    /// Used right before reading the screen and before every action, so a missing answer fails closed.
    func blockReason(bundleID: String?, name: String?, policy: Policy) -> String? {
        let shown = name ?? bundleID ?? L("this app", "这个应用")
        switch decision(bundleID: bundleID, name: name, policy: policy) {
        case .allowed, .blocked: return nil
        case .denied: return L("You did not allow DeepDive to operate “\(shown)”", "你没有允许 DeepDive 操作「\(shown)」")
        case .ask: return L("You have not yet allowed DeepDive to operate “\(shown)”", "还没有得到你的允许操作「\(shown)」")
        }
    }

    /// Asks if needed and records the answer. Returns the decision afterwards and whether a dialog was shown.
    func ensure(_ request: ConsentRequest, policy: Policy) async -> (decision: ConsentDecision, asked: Bool) {
        let current = decision(bundleID: request.bundleID, name: request.name, policy: policy)
        guard current == .ask else { return (current, false) }
        guard let ask, let answer = await ask(request) else { return (.ask, ask != nil) }
        record(answer, for: request)
        return (answer == .deny ? .denied : .allowed, true)
    }

    func record(_ answer: ConsentAnswer, for request: ConsentRequest) {
        switch answer {
        case .always:
            store.allow(key: request.key, name: request.name)
        case .temporary:
            lock.lock()
            temporary[request.key] = now().addingTimeInterval(Self.temporarySeconds)
            denied.remove(request.key)
            lock.unlock()
        case .deny:
            lock.lock()
            denied.insert(request.key)
            temporary[request.key] = nil
            lock.unlock()
        }
    }
}

/// The consent dialog. The default button (Return) is 不允许: as with the confirmation for risky actions,
/// a reflexive Return must never let DeepDive read an app. There is no voice answer: consent takes a click.
enum ConsentPrompt {
    static func message(_ name: String) -> String { L("Allow DeepDive to operate “\(name)”?", "允许 DeepDive 操作「\(name)」吗？") }

    static func detail(_ name: String) -> String {
        L("If you allow it, DeepDive reads the front window of “\(name)” (its content is sent to the model provider you set up) and clicks and types in it.", "允许后，DeepDive 会读取「\(name)」最前面的窗口（内容发给你设置的模型服务商），并在里面点击和输入。")
            + L("\n\n“Allow for 8 Hours” also ends when DeepDive quits. You can revoke both at any time in Privacy & Safety.", "\n\n「允许 8 小时」在退出 DeepDive 后也会失效。两种允许都可以在“隐私与安全”设置里随时撤销。")
    }

    @MainActor
    static func alert(for request: ConsentRequest) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message(request.name)
        alert.informativeText = detail(request.name)
        if let url = request.appURL { alert.icon = NSWorkspace.shared.icon(forFile: url.path) }
        alert.addButton(withTitle: L("Don't Allow", "不允许"))  // default (Return) is the safe choice
        alert.addButton(withTitle: L("Allow for 8 Hours", "允许 8 小时"))
        alert.addButton(withTitle: L("Always Allow", "始终允许"))
        return alert
    }

    static func answer(for response: NSApplication.ModalResponse) -> ConsentAnswer {
        switch response {
        case .alertSecondButtonReturn: .temporary
        case .alertThirdButtonReturn: .always
        default: .deny
        }
    }
}

// MARK: - Agent hooks

extension Agent {
    /// Before the screen is read: asks about the app in front if this task has no answer for it yet.
    /// If the user says no (or the dialog is stopped), the snapshot shows the app as blocked, so nothing
    /// from it reaches the model.
    func askConsentForFrontmost() async {
        guard let consent, let pid = ScreenReader.frontmostPID(), pid != getpid(),
              let app = NSRunningApplication(processIdentifier: pid)
        else { return }
        let request = ConsentRequest(bundleID: app.bundleIdentifier, name: app.localizedName ?? L("Unknown app", "未知应用"), appURL: app.bundleURL)
        guard await consent.ensure(request, policy: policy).asked else { return }
        // The dialog took focus; wait until the app is back in front before reading it.
        for _ in 0..<20 {
            if ScreenReader.frontmostPID() == pid { break }
            try? await Task.sleep(nanoseconds: 75_000_000)
        }
    }

    /// Before open_app: the app must be allowed (asks if needed). Throws when the user says no.
    func requireConsent(appURL: URL, bundleID: String?, name: String) async throws {
        guard let consent else { return }
        let shown = FileManager.default.displayName(atPath: appURL.path)
        let request = ConsentRequest(bundleID: bundleID, name: shown.isEmpty ? name : shown, appURL: appURL)
        let (decision, _) = await consent.ensure(request, policy: policy)
        try Task.checkCancellation()
        guard decision == .allowed else {
            throw ToolError("The user did not allow DeepDive to operate \(name). Do not open it again; ask the user what to do instead, or finish.")
        }
    }

    /// Before every action: the app in front must have been allowed.
    func consentBlockReason(_ app: NSRunningApplication?) -> String? {
        consent?.blockReason(bundleID: app?.bundleIdentifier, name: app?.localizedName, policy: policy)
    }
}
