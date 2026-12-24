import SwiftUI

/// The steps of a skill, numbered.
struct SkillStepList: View {
    let steps: [SkillStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in SkillStepLine(number: i + 1, step: step) }
        }
    }
}

private struct SkillStepLine: View {
    let number: Int
    let step: SkillStep

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number).").foregroundStyle(.tertiary).monospacedDigit()
            Text(step.title()).foregroundStyle(step.action == .model ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
            if step.confirm {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                    .help(L("Asks for your confirmation every time", "每次都会请你确认"))
            }
            Spacer(minLength: 0)
            if let pages = step.pages, !pages.isEmpty {
                Text(pages.joined(separator: ", ")).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .font(.system(size: 12))
    }
}

/// "Save as Skill": shows exactly what will be stored before anything is.
struct SaveSkillView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SkillDraft
    @State private var name: String
    @State private var names: [String: String]
    @State private var task: String
    @State private var taskEdited = false
    @State private var failed = false

    init(model: AppModel, draft: SkillDraft) {
        self.model = model
        let names = Dictionary(uniqueKeysWithValues: zip(draft.typedTexts, SkillDraft.suggestedNames(draft.typedTexts.count)))
        _draft = State(initialValue: draft)
        _names = State(initialValue: names)
        _task = State(initialValue: draft.template(names: names))
        _name = State(initialValue: String(AppModel.oneLine(draft.template(names: names), limit: Skill.maxNameLength)))
    }

    private var skill: Skill? { draft.skill(name: name, task: task, names: names) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Save as Skill", "存为技能")).font(.title2.weight(.semibold))
                Text(L("These steps are stored on this Mac only. Text typed for you is left out.", "下面这些步骤只保存在这台 Mac 上。替你输入的文字不会保存。"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            field(L("Name", "名称")) { TextField("", text: $name) }
            field(L("Task", "任务")) {
                TextField("", text: Binding(get: { task }, set: { if $0 != task { task = $0; taskEdited = true } }), axis: .vertical)
                    .lineLimit(1...4)
            }
            if !draft.typedTexts.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Texts that change each time", "每次会变的文字")).font(.headline)
                    Text(L("Name them; you fill them in when you run the skill. Without a name, the model writes that part.", "给它们起个名字，运行技能时再填内容。名字留空，就由模型来写这一段。"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(draft.typedTexts, id: \.self) { text in
                        HStack {
                            TextField("", text: nameBinding(text)).frame(width: 130)
                            Text(L("this time: “\(AppModel.oneLine(text, limit: 50))”", "这次是“\(AppModel.oneLine(text, limit: 50))”"))
                                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            Text(L("Steps", "步骤")).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(draft.steps.enumerated()), id: \.element.id) { i, s in
                        HStack(alignment: .firstTextBaseline) {
                            SkillStepLine(number: i + 1, step: shown(s))
                            Button { draft.steps.removeAll { $0.id == s.id } } label: { Image(systemName: "xmark.circle") }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .help(L("Leave this step out", "去掉这一步"))
                        }
                    }
                }
                .padding(10)
            }
            .frame(minHeight: 100, maxHeight: 220)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            HStack {
                if failed {
                    Text(L("The skill could not be saved.", "技能没能保存。")).foregroundStyle(.red)
                } else if skill == nil {
                    Text(L("Needs a name, at least one step, and different names for the texts.", "需要名称和至少一个步骤，各段文字的名字也不能相同。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("Cancel", "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save", "保存")) {
                    guard let skill else { return }
                    if model.saveSkill(skill) { dismiss() } else { failed = true }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(skill == nil)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .frame(width: 520)
    }

    private func field<V: View>(_ title: String, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            content()
        }
    }

    private func nameBinding(_ text: String) -> Binding<String> {
        Binding(get: { names[text] ?? "" }, set: {
            names[text] = $0
            // Once the task was edited by hand it is the user's.
            if !taskEdited { task = draft.template(names: names) }
        })
    }

    private func shown(_ s: SkillDraft.Step) -> SkillStep {
        guard let typed = s.typed else { return s.step }
        let parameter = SkillDraft.cleanName(names[typed] ?? "")
        guard !parameter.isEmpty else { return .handOff }
        var step = s.step
        step.parameter = parameter
        return step
    }
}

/// All saved skills.
struct SkillsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SkillStore
    @Environment(\.dismiss) private var dismiss
    @State private var open: UUID?
    @State private var toDelete: Skill?
    @State private var problem: String?
    @State private var renaming: UUID?
    @State private var newName = ""
    @FocusState private var nameFocused: Bool
    /// What is filled in for the open skill. Never stored.
    @State private var values: [String: String] = [:]

    init(model: AppModel, open: UUID? = nil, renaming: Skill? = nil) {
        self.model = model
        store = model.skills
        _renaming = State(initialValue: renaming?.id)
        _newName = State(initialValue: renaming?.name ?? "")
        _open = State(initialValue: open)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Skills", "技能")).font(.title2.weight(.semibold))
                Text(L("Tasks that worked, saved as steps. After a task finishes, choose Save as Skill… below it.", "把做成功的任务存成步骤。任务完成后，点它下方的“存为技能…”。"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if store.skills.isEmpty {
                Text(L("No skills yet.", "还没有技能。")).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(store.skills) { skill in
                            row(skill)
                            if skill.id != store.skills.last?.id { Divider() }
                        }
                    }
                    .padding(12)
                }
                .frame(minHeight: 160, maxHeight: 380)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            }
            HStack {
                if let problem {
                    Text(problem).foregroundStyle(.red)
                } else if store.unreadable > 0 {
                    Text(L("Files that could not be read: \(store.unreadable)", "有 \(store.unreadable) 个文件无法读取")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("Done", "完成")) { dismiss() }
                    // While a name is edited, Return saves the name.
                    .keyboardShortcut(renaming == nil ? .defaultAction : nil)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onAppear { store.reload() }
        .confirmationDialog(L("Delete “\(toDelete?.name ?? "")”?", "删除“\(toDelete?.name ?? "")”？"),
                            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), presenting: toDelete) { skill in
            Button(L("Delete", "删除"), role: .destructive) {
                problem = store.delete(skill) ? nil : L("The skill could not be deleted.", "技能没能删除。")
            }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: { _ in
            Text(L("This cannot be undone.", "删除后无法恢复。"))
        }
    }

    private func rename(_ skill: Skill) {
        problem = store.rename(skill, to: newName) ? nil : L("The skill could not be renamed.", "技能没能改名。")
        if problem == nil { renaming = nil }
    }

    private func nameEditor(_ skill: Skill) -> some View {
        HStack {
            TextField(L("Name", "名称"), text: $newName)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .onAppear { nameFocused = true }
            Button(L("Cancel", "取消")) { renaming = nil; problem = nil }.keyboardShortcut(.cancelAction)
            Button(L("Save", "保存")) { rename(skill) }
                .keyboardShortcut(.defaultAction)
                .disabled(Skill.cleanName(newName) == nil)
        }
    }

    @ViewBuilder private func row(_ skill: Skill) -> some View {
        if renaming == skill.id { nameEditor(skill) } else { header(skill) }
        if open == skill.id { details(skill) }
    }

    private func header(_ skill: Skill) -> some View {
        HStack {
            Button {
                open = open == skill.id ? nil : skill.id
                values = [:]
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: open == skill.id ? "chevron.down" : "chevron.right").font(.system(size: 10)).frame(width: 12)
                    Text(skill.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(L("steps: \(skill.steps.count)", "\(skill.steps.count) 步")).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                newName = skill.name
                problem = nil
                renaming = skill.id
            } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless)
                .help(L("Rename", "改名"))
            Button { toDelete = skill } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help(L("Delete", "删除"))
        }
    }

    private func details(_ skill: Skill) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(skill.task).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SkillStepList(steps: skill.steps)
            ForEach(skill.parameters, id: \.self) { name in
                HStack(alignment: .firstTextBaseline) {
                    Text(name).font(.callout).lineLimit(1).frame(width: 110, alignment: .leading)
                    TextField(L("Leave empty to let the model write it", "留空则由模型来写"),
                              text: Binding(get: { values[name] ?? "" }, set: { values[name] = $0 }), axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)
                }
            }
            HStack {
                Text(L("If a step does not fit the screen, the model takes over.", "某一步和当前屏幕对不上时，由模型接着做。"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Run", "运行")) {
                    dismiss()
                    model.run(skill, values: values)
                }
                .disabled(model.running || !model.canRun)
            }
        }
        .padding(.leading, 18)
    }
}
