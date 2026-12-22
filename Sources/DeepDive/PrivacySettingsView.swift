import AppKit
import SwiftUI

/// Per-app consent (review and revoke "始终允许"), task history and the menu-bar-only switch.
struct PrivacySettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var history: TaskHistory
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PrefKey.perAppConsent) private var consentOn = true
    @AppStorage(PrefKey.historyEnabled) private var historyOn = true
    @AppStorage(PrefKey.menuBarOnly) private var menuBarOnly = false
    @State private var allowed: [AllowedApp] = []
    @State private var hasTemporary = false

    init(model: AppModel) {
        self.model = model
        history = model.history
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Privacy & Safety", "隐私与安全")).font(.title2.weight(.semibold))
                Text(L("Apps on the blocklist are never read or operated. No setting here changes that.", "黑名单里的应用永远不会被读取或操作，这里的设置也不能改变这一点。"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.bottom, 8)

            Form {
                Section {
                    Toggle(L("Ask me before reading or operating an app for the first time", "第一次读取或操作某个应用前先问我"), isOn: $consentOn)
                    if allowed.isEmpty {
                        Text(L("No apps are always allowed yet.", "还没有“始终允许”的应用。")).foregroundStyle(.secondary)
                    } else {
                        ForEach(allowed) { app in
                            HStack {
                                Text(app.name)
                                Text(app.key.hasPrefix("name:") ? "" : app.key).font(.caption).foregroundStyle(.tertiary)
                                Spacer()
                                Button(L("Remove", "移除")) { revoke(app) }.controlSize(.small)
                            }
                        }
                    }
                    if hasTemporary {
                        HStack {
                            Text(L("Some apps are allowed for 8 hours.", "有应用处于“允许 8 小时”。"))
                            Spacer()
                            Button(L("End Now", "立即失效")) {
                                model.consentGate.forgetTemporary()
                                hasTemporary = false
                            }
                            .controlSize(.small)
                        }
                    }
                } header: {
                    Text(L("Allowed apps", "已允许的应用"))
                } footer: {
                    Text(consentOn
                        ? L("“Allow for 8 Hours” also ends when DeepDive quits. After you remove an app, DeepDive asks again next time.", "“允许 8 小时”在退出 DeepDive 后也会失效。移除后，下次会再问你。")
                        : L("Off: DeepDive reads and operates the frontmost app without asking (except apps on the blocklist).", "已关闭：DeepDive 会直接读取和操作最前面的应用（黑名单除外）。"))
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section(L("Task history", "任务历史")) {
                    Toggle(L("Keep task history (on this Mac only)", "记录任务历史（只存在本机）"), isOn: $historyOn)
                    HStack {
                        Text(L("\(history.entries.count) entries", "\(history.entries.count) 条记录")).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("View…", "查看…")) {
                            dismiss()
                            // After this sheet has closed: one sheet at a time.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { model.showHistory = true }
                        }
                        Button(L("Clear History", "清除历史"), role: .destructive) { history.clear() }
                            .disabled(history.entries.isEmpty)
                    }
                }

                Section(L("Menu bar", "菜单栏")) {
                    Toggle(L("Show only in the menu bar (hide the Dock icon)", "只在菜单栏显示（隐藏程序坞图标）"), isOn: $menuBarOnly)
                        .onChange(of: menuBarOnly) { _, on in AppModel.applyMenuBarOnly(on) }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, -20)

            HStack {
                Spacer()
                Button(L("Done", "完成")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 500, height: 560)
        .onAppear {
            allowed = model.consentStore.apps
            hasTemporary = model.consentGate.hasTemporary
        }
    }

    private func revoke(_ app: AllowedApp) {
        model.consentStore.revoke(app.key)
        allowed = model.consentStore.apps
    }
}
