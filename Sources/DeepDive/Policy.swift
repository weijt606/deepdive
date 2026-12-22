import AppKit

/// What DeepDive may look at and operate. Blocked apps and sites are neither read nor sent to the model,
/// and no input is sent while they are in front.
struct Policy {
    var blockedBundleIDs: Set<String>
    var blockedBundlePrefixes: [String]
    var blockedNameWords: [String]
    var blockedDomains: [String]

    static let defaultBundleIDs: Set<String> = [
        // Terminals
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper",
        "com.termius-dmg.mac", "com.panic.Prompt3", "org.tabby",
        // Password managers and keychains
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "com.apple.keychainaccess", "com.apple.Passwords", "com.lastpass.LastPass", "com.dashlane.Dashlane",
        "org.keepassxc.keepassxc",
        // Crypto wallets
        "com.ledger.live",
        // Security and system settings
        "com.apple.systempreferences", "com.apple.Settings",
        // Code editors and IDEs (integrated terminals, source code, .env files)
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92",
        "com.exafunction.windsurf", "dev.zed.Zed", "com.apple.dt.Xcode", "com.sublimetext.4",
        "com.panic.Nova",
        // Database and API clients
        "com.tinyapp.TablePlus", "com.sequel-ace.sequel-ace", "org.dbeaver.DBeaverCommunity",
        "io.dbeaver.DBeaverCommunity", "com.postmanlabs.mac", "com.mongodb.compass",
        "eu.beekeeperstudio.desktop", "com.insomnia.app",
        // Script runners: they would give the model a shell
        "com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.shortcuts", "com.apple.Console",
        "com.apple.ActivityMonitor", "com.apple.DiskUtility",
        // Containers: Docker Desktop opens a shell inside any container
        "com.docker.docker",
        // System security prompts (keychain access, Gatekeeper "Open", authentication, alerts)
        "com.apple.SecurityAgent", "com.apple.CoreServicesUIAgent", "com.apple.coreautha",
        "com.apple.LocalAuthenticationUIAgent", "com.apple.UserNotificationCenter", "com.apple.loginwindow",
        // Remote control of other machines
        "com.apple.ScreenSharing", "com.apple.RemoteDesktop", "com.microsoft.rdc.macos",
        "com.realvnc.vncviewer", "com.teamviewer.TeamViewer", "com.anydesk.anydeskmacos",
        "com.apple.ScreenContinuity",
        // Devices and whole-Mac data: remote erase and locations, moving all data to or from this Mac
        "com.apple.findmy", "com.apple.MigrateAssistant",
        // DeepDive itself: the model must never press its own confirmation buttons.
        "local.deepdive.DeepDive",
    ]
    static let defaultBundlePrefixes = ["com.jetbrains.", "com.google.android.studio"]
    static let defaultNameWords = [
        "terminal", "iterm", "ghostty", "warp", "终端", "1password", "bitwarden", "keychain", "钥匙串",
        "passwords", "密码", "system settings", "系统设置", "deepdive",
        "script editor", "脚本编辑器", "automator", "自动操作", "shortcuts", "快捷指令", "console", "控制台",
        "activity monitor", "活动监视器", "disk utility", "磁盘工具", "screen sharing", "屏幕共享",
        "remote desktop", "远程桌面", "teamviewer", "anydesk", "vnc",
        "keepassxc", "lastpass", "dashlane", "enpass", "proton pass", "authy", "ledger live",
        "iphone mirroring", "iphone 镜像", "find my", "查找", "migration assistant", "迁移助理",
    ]
    static let defaultDomains = [
        // Cloud and hosting consoles
        "console.aws.amazon.com", "signin.aws.amazon.com", "console.cloud.google.com", "portal.azure.com",
        "dash.cloudflare.com", "vercel.com", "app.netlify.com", "supabase.com", "dashboard.heroku.com",
        "cloud.digitalocean.com", "cloud.mongodb.com", "app.planetscale.com", "console.nebius.com",
        "tokenfactory.nebius.com", "console.aliyun.com", "console.cloud.tencent.com",
        "console.firebase.google.com",
        // AI provider consoles (API keys)
        "platform.openai.com", "console.anthropic.com", "platform.deepseek.com", "console.mistral.ai",
        "openrouter.ai/settings", "aistudio.google.com/apikey", "aistudio.google.com/app/apikey",
        "huggingface.co/settings",
        // Payments, accounts and secrets
        "dashboard.stripe.com", "accounts.google.com", "myaccount.google.com", "passwords.google.com",
        "appleid.apple.com", "account.apple.com", "icloud.com/find", "account.microsoft.com",
        "account.proton.me",
        // Password manager web vaults (1Password team vaults live on any subdomain)
        "1password.com", "1password.eu", "1password.ca", "vault.bitwarden.com", "vault.bitwarden.eu",
        "lastpass.com/vault", "app.dashlane.com", "pass.proton.me",
        // Repository settings and tokens
        "github.com/settings", "gitlab.com/-/user_settings", "gitlab.com/-/profile",
        // Package registry tokens
        "npmjs.com/settings", "pypi.org/manage/account",
    ]

    static func load() -> Policy {
        let values = Config.values()
        func list(_ key: String) -> [String] {
            (values[key] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        var ids = defaultBundleIDs.union(list("DEEPDIVE_BLOCK_APPS"))
        ids.subtract(list("DEEPDIVE_ALLOW_APPS").filter { $0 != "local.deepdive.DeepDive" })
        return Policy(
            blockedBundleIDs: ids,
            blockedBundlePrefixes: defaultBundlePrefixes,
            blockedNameWords: defaultNameWords,
            blockedDomains: defaultDomains + list("DEEPDIVE_BLOCK_DOMAINS").map { $0.lowercased() })
    }

    // MARK: - Checks

    func appBlockReason(bundleID: String?, name: String?) -> String? {
        if let id = bundleID {
            if id == Bundle.main.bundleIdentifier || blockedBundleIDs.contains(id)
                || blockedBundlePrefixes.contains(where: { id.hasPrefix($0) })
            {
                return L("The app \(name ?? id) is on the blocklist", "应用 \(name ?? id) 在黑名单里")
            }
        }
        // Only fall back to the name when the app couldn't be resolved to a bundle id.
        if bundleID == nil, let lower = name?.lowercased(), blockedNameWords.contains(where: { lower.contains($0) }) {
            return L("The app \(name!) is on the blocklist", "应用 \(name!) 在黑名单里")
        }
        return nil
    }

    /// Pages that may be shown even though they are not http(s).
    static let allowedSpecialPages = ["about:blank", "about:newtab", "chrome://newtab", "edge://newtab", "favorites://"]

    func urlBlockReason(_ url: URL?) -> String? {
        guard let url else { return nil }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme != "http" && scheme != "https" {
            let lower = url.absoluteString.lowercased()
            if Self.allowedSpecialPages.contains(where: { lower.hasPrefix($0) }) { return nil }
            return L("\(scheme.isEmpty ? "Such" : scheme + "://") pages (local files or internal browser pages) may not be read", "\(scheme.isEmpty ? "这种" : scheme + "://") 页面（本地文件或浏览器内部页面）不允许读取")
        }
        guard let host = Self.normalizedHost(url) else { return L("Addresses without a domain may not be read", "没有域名的网址不允许读取") }
        let path = Self.normalizedPath(url)
        for rule in blockedDomains {
            let parts = rule.split(separator: "/", maxSplits: 1).map(String.init)
            let domain = parts[0]
            guard host == domain || host.hasSuffix("." + domain) else { continue }
            if parts.count == 2, !path.hasPrefix("/" + parts[1].lowercased()) { continue }
            return L("The website \(host) is on the blocklist", "网站 \(host) 在黑名单里")
        }
        return nil
    }

    /// Identifies "the same page" across checks: the host for web pages, the whole URL otherwise.
    /// Navigation within one site (SPA routes, #fragments) keeps the same key.
    static func pageKey(_ url: URL) -> String {
        normalizedHost(url) ?? url.absoluteString.lowercased()
    }

    /// Lowercased host without trailing dots ("Dashboard.Stripe.com." → "dashboard.stripe.com").
    static func normalizedHost(_ url: URL) -> String? {
        guard var host = url.host?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }

    /// Lowercased, percent-decoded path with "." / ".." resolved and repeated slashes collapsed.
    static func normalizedPath(_ url: URL) -> String {
        var path = (url.standardized.path.removingPercentEncoding ?? url.standardized.path).lowercased()
        while path.contains("//") { path = path.replacingOccurrences(of: "//", with: "/") }
        return path
    }

    /// App names given to open_app must be plain names, never paths.
    static func isPlainAppName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        return !n.isEmpty && !n.contains("/") && !n.hasPrefix("~") && !n.hasPrefix(".")
    }

    static let appFolders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                             "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]

    /// Finds an installed app by name, only in the standard Applications folders (never Downloads etc.).
    /// Matches the bundle's file name, or the localized name of a running app installed there.
    static func installedApp(named name: String) -> URL? {
        guard isPlainAppName(name) else { return nil }
        let file = name.hasSuffix(".app") ? name : name + ".app"
        let fm = FileManager.default
        for dir in appFolders {
            if let entries = try? fm.contentsOfDirectory(atPath: dir),
               let match = entries.first(where: { $0.caseInsensitiveCompare(file) == .orderedSame })
            {
                return URL(fileURLWithPath: dir).appendingPathComponent(match)
            }
        }
        // Finder lives outside the Applications folders. Without this the model turns to Spotlight, which asks first.
        if ["finder.app", "访达.app"].contains(file.lowercased()) {
            return URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        }
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame
        }), let url = running.bundleURL, isInAppFolder(url) {
            return url
        }
        return nil
    }

    static func isInAppFolder(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return appFolders.contains { path.hasPrefix($0 + "/") }
    }

    /// Resolves an app name (as passed to `open -a`) to its bundle id.
    static func bundleID(forAppNamed name: String) -> String? {
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame
        }) {
            return running.bundleIdentifier
        }
        let file = name.hasSuffix(".app") ? name : name + ".app"
        let dirs = ["/Applications", "/Applications/Utilities", "/System/Applications",
                    "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        for dir in dirs {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(file)
            if let id = Bundle(url: url)?.bundleIdentifier { return id }
        }
        return nil
    }

    // MARK: - Redaction

    private static let secretPatterns: [NSRegularExpression] = [
        #"sk-[A-Za-z0-9_\-]{16,}"#,
        #"AKIA[0-9A-Z]{16}"#,
        #"gh[pousr]_[A-Za-z0-9]{30,}"#,
        #"github_pat_[A-Za-z0-9_]{30,}"#,
        #"xox[abprs]-[A-Za-z0-9\-]{10,}"#,
        #"eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}"#,
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
        #"(?i)(?<![a-z])(api[_-]?key|secret|token|password|passwd|pwd)(?![a-z])\s*[:=]\s*\S+"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// Long runs that might be keys. Only redacted when they look random (see `looksLikeSecret`),
    /// so long URLs, file paths and slugs stay readable.
    private static let longRunPatterns: [NSRegularExpression] = [
        #"[A-Za-z0-9_\-]{32,}"#,
        #"[A-Za-z0-9+/]{40,}={0,2}"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    static func looksLikeSecret(_ run: String) -> Bool {
        let hasDigit = run.contains(where: \.isNumber)
        let hasLower = run.contains(where: \.isLowercase)
        let hasUpper = run.contains(where: \.isUppercase)
        // Path-like: every "/"-separated part is short, as in URLs and file paths.
        let longestPart = run.split(separator: "/").map(\.count).max() ?? 0
        if longestPart < 20 { return false }
        // Slug-like: words joined with hyphens or underscores.
        let separators = run.filter { $0 == "-" || $0 == "_" }.count
        if separators >= 3 && !(hasDigit && hasUpper) { return false }
        // Random-looking: mixed classes (base64-style), or long lowercase hex.
        let isHex = run.allSatisfy { $0.isHexDigit }
        return (hasDigit && hasLower && hasUpper) || (isHex && hasDigit && run.count >= 32)
    }

    /// Masks strings that look like credentials before anything is sent to the model.
    static func redact(_ text: String) -> String {
        var s = text
        for re in secretPatterns {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "[REDACTED]")
        }
        for re in longRunPatterns {
            let matches = re.matches(in: s, range: NSRange(s.startIndex..., in: s))
            for m in matches.reversed() {
                guard let r = Range(m.range, in: s), looksLikeSecret(String(s[r])) else { continue }
                s.replaceSubrange(r, with: "[REDACTED]")
            }
        }
        return s
    }

    // MARK: - Risky actions

    private static let riskyWords = [
        "send", "发送", "delete", "删除", "remove", "移除", "erase", "抹掉", "清空", "empty trash",
        "trash", "废纸篓", "move to bin",
        "pay", "支付", "付款", "purchase", "购买", "buy", "checkout", "结算", "下单", "order",
        "submit", "提交", "post", "发布", "发表", "publish", "transfer", "转账", "sign out", "退出登录",
        "uninstall", "卸载", "reset", "重置", "format",
    ]

    /// Labels of buttons that usually do something hard to undo.
    /// A short search on a well-known search engine. It goes ahead without asking: whoever wrote the page that
    /// might have asked for it cannot see the words, unlike the address of their own site. Only the exact results
    /// page with nothing but the search words counts, because other paths and parameters can redirect elsewhere
    /// (google.com/url, btnI). DuckDuckGo is left out: "!" and "\\" in the words redirect there.
    static func isPlainWebSearch(_ url: URL) -> Bool {
        let engines = ["google.com": ("/search", "q"), "bing.com": ("/search", "q"), "baidu.com": ("/s", "wd")]
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = normalizedHost(url),
              let (path, name) = engines[host.hasPrefix("www.") ? String(host.dropFirst(4)) : host],
              parts.percentEncodedPath == path, let items = parts.queryItems, items.count == 1, items[0].name == name,
              let words = items[0].value?.replacingOccurrences(of: "+", with: " "), !words.isEmpty, words.count <= 120
        else { return false }
        // Something that looks like a secret is never searched for without asking.
        return redact(words) == words
    }

    static func looksRisky(_ label: String) -> Bool {
        let l = label.lowercased()
        return riskyWords.contains { l.contains($0) }
    }
}
