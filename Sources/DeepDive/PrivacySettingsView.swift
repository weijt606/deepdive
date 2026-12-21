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

    init(model: AppModel) {
        self.model = model
        history = model.history
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("隐私与安全").font(.title2.weight(.semibold))
                Text("黑名单里的应用永远不会被读取或操作，这里的设置也不能改变这一点。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.bottom, 8)

            Form {
                Section {
                    Toggle("第一次读取或操作某个应用前先问我", isOn: $consentOn)
                    if allowed.isEmpty {
                        Text("还没有“始终允许”的应用。").foregroundStyle(.secondary)
                    } else {
                        ForEach(allowed) { app in
                            HStack {
                                Text(app.name)
                                Text(app.key.hasPrefix("name:") ? "" : app.key).font(.caption).foregroundStyle(.tertiary)
                                Spacer()
                                Button("移除") { revoke(app) }.controlSize(.small)
                            }
                        }
                    }
                } header: {
                    Text("已允许的应用")
                } footer: {
                    Text(consentOn
                        ? "“仅这一次”只对当前任务有效。移除后，下次会再问你。"
                        : "已关闭：DeepDive 会直接读取和操作最前面的应用（黑名单除外）。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("任务历史") {
                    Toggle("记录任务历史（只存在本机）", isOn: $historyOn)
                    HStack {
                        Text("\(history.entries.count) 条记录").foregroundStyle(.secondary)
                        Spacer()
                        Button("查看…") {
                            dismiss()
                            // After this sheet has closed: one sheet at a time.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { model.showHistory = true }
                        }
                        Button("清除历史", role: .destructive) { history.clear() }
                            .disabled(history.entries.isEmpty)
                    }
                }

                Section("菜单栏") {
                    Toggle("只在菜单栏显示（隐藏程序坞图标）", isOn: $menuBarOnly)
                        .onChange(of: menuBarOnly) { _, on in AppModel.applyMenuBarOnly(on) }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, -20)

            HStack {
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 500, height: 560)
        .onAppear { allowed = model.consentStore.apps }
    }

    private func revoke(_ app: AllowedApp) {
        model.consentStore.revoke(app.key)
        allowed = model.consentStore.apps
    }
}
