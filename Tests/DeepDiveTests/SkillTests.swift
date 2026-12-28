import Foundation
import Testing
@testable import deepdive

@Suite("Saving a task as a skill")
struct SkillTests {
    private let desktop = FakeBackend()
    private let host = FakeHost()

    /// Runs a task in which the model makes these calls one after another, and returns what was recorded.
    private func record(_ calls: [(String, JSON)], task: String = "do it", interrupting: Bool = false) async throws -> SkillDraft? {
        let replies = try calls.map { try toolReply($0.0, $0.1) } + [try toolReply("finish", ["summary": "ok"])]
        let server = try await MockServer(replies)
        defer { server.stop() }
        let client = LLMClient(config: LLMConfig(apiKey: "k", baseURL: server.baseURL, model: "m", vision: false, stream: false))
        let agent = Agent(client: client, policy: fakePolicy, host: host, backend: desktop)
        #expect(await agent.run(task: task, interrupting: interrupting) == .finished)
        return agent.recording
    }

    @Test func recordsWhatWasDoneByRoleAndLabel() async throws {
        let draft = try #require(try await record([
            ("click", ["element_id": 1]), ("type_text", ["text": "buy milk"]), ("press_keys", ["keys": "cmd+s"]),
        ], task: "write buy milk in Notes"))
        #expect(draft.steps.map(\.step.action) == [.click, .typeText, .pressKeys])
        #expect(draft.steps[0].step.role == "AXButton" && draft.steps[0].step.label == "New Note")
        #expect(draft.steps.allSatisfy { $0.step.app == "com.apple.Notes" })
        #expect(draft.steps[1].step.focusedRole == "AXTextArea")
        #expect(draft.typedTexts == ["buy milk"])
        #expect(draft.template(names: ["buy milk": "item"]) == "write {item} in Notes")
    }

    @Test func theStoredFileHasNoTypedTextAndNoIds() async throws {
        let draft = try #require(try await record([("click", ["element_id": 1]), ("type_text", ["text": "buy milk"])], task: "write buy milk"))
        let names = ["buy milk": "item"]
        let skill = try #require(draft.skill(name: "Note", task: draft.template(names: names), names: names))
        let json = String(decoding: try SkillStore.encode(skill), as: UTF8.self)
        #expect(!json.contains("milk"))
        #expect(!json.contains("element_id"))
        #expect(skill.parameters == ["item"])
        #expect(skill.steps.last?.parameter == "item")
        #expect(SkillStore.decode(Data(json.utf8))?.steps == skill.steps)
    }

    @Test func aFilledFormBecomesOneStepAndParameterPerField() async throws {
        desktop.shown = [("AXTextField", "Name"), ("AXTextField", "Phone")]
        desktop.values = ["1": "Ada Lovelace", "2": "5551234"]
        let form: JSON = ["fields": [["element_id": 1, "text": "Ada Lovelace"], ["element_id": 2, "text": "5551234"]]]
        let draft = try #require(try await record([("fill_form", form)], task: "add Ada Lovelace, 5551234"))
        #expect(draft.steps.map(\.step.action) == [.typeText, .typeText] && draft.steps.allSatisfy { $0.step.replace == true })
        #expect(draft.template(names: ["Ada Lovelace": "name", "5551234": "phone"]) == "add {name}, {phone}")
    }

    @Test func aTextWithoutANameIsLeftToTheModel() async throws {
        let draft = try #require(try await record([("click", ["element_id": 1]), ("type_text", ["text": "a poem"])]))
        let skill = try #require(draft.skill(name: "Poem", task: "write", names: ["a poem": " "]))
        #expect(skill.steps.map(\.action) == [.click, .model])
        #expect(!String(decoding: try SkillStore.encode(skill), as: UTF8.self).contains("poem"))
    }

    @Test func twoTextsNeedDifferentNames() async throws {
        let draft = try #require(try await record([("type_text", ["text": "aa"]), ("type_text", ["text": "bb"])]))
        #expect(draft.skill(name: "x", task: "t", names: ["aa": "n", "bb": "n"]) == nil)
        #expect(draft.skill(name: "x", task: "t", names: ["aa": "n", "bb": "m"]) != nil)
        #expect(draft.skill(name: " ", task: "t", names: ["aa": "n", "bb": "m"]) == nil)
    }

    @Test(arguments: [("AXStaticText", "Dear Anna"), ("AXLink", "Bank statement"), ("AXRow", "Mail from Bob"), ("AXButton", String(repeating: "x", count: 81)),
                      ("AXButton", "password=hunter2hunter2")])
    func screenContentIsNotRecorded(_ role: String, _ label: String) async throws {
        desktop.shown = [(role, label)]
        let draft = try #require(try await record([("click", ["element_id": 1])]))
        #expect(draft.steps.map(\.step) == [.handOff])
        #expect(!draft.isWorthSaving)
        #expect(draft.skill(name: "x", task: "t", names: [:]) == nil)
    }

    @Test func passwordFieldsAndTogglesAreLeftToTheModel() async throws {
        desktop.focused = ElementSummary(role: "AXTextField", subrole: "AXSecureTextField")
        #expect(try await record([("type_text", ["text": "abc"])])?.steps.map(\.step) == [.handOff])
        desktop.shown = [("AXTextField", "Password")]
        #expect(try await record([("type_text", ["text": "abc", "element_id": 1])])?.steps.map(\.step) == [.handOff])
        desktop.shown = [("AXCheckBox", "Wrap lines")]
        #expect(try await record([("click", ["element_id": 1])])?.steps.map(\.step) == [.handOff])
    }

    @Test func switchingACheckedMenuItemOffIsLeftToTheModel() async throws {
        desktop.shown = [("AXMenuItem", "Bold")]
        #expect(try await record([("click", ["element_id": 1])])?.steps.map(\.step.action) == [.click])
        desktop.marked = ["Bold"]
        #expect(try await record([("click", ["element_id": 1])])?.steps.map(\.step) == [.handOff])
    }

    @Test func pageTabsAndRecentFilesAreContent() async throws {
        desktop.shown = [("AXRadioButton", "My bank")]
        desktop.focused = ElementSummary(role: "AXRadioButton", subrole: "AXTabButton")
        #expect(try await record([("click", ["element_id": 1])])?.steps.map(\.step) == [.handOff])
        desktop.shown = [("AXMenuItem", "salary.numbers")]
        desktop.focused = ElementSummary(role: "AXMenuItem")
        desktop.menu = MenuItemInfo(shortcut: nil, parentTitles: ["Open Recent", "File"])
        #expect(try await record([("click", ["element_id": 1])])?.steps.map(\.step) == [.handOff])
    }

    @Test func addressesAndKeysThatCarryTextAreNotRecorded() {
        #expect(SkillRecorder.isStorable(url: "https://example.com/new"))
        #expect(SkillRecorder.isStorable(url: "example.com"))
        for url in ["https://example.com/?q=private", "https://example.com/#x", "https://me:pw@example.com/"] {
            #expect(!SkillRecorder.isStorable(url: url))
        }
        for keys in ["cmd+n", "return", "ctrl+a", "cmd+shift+s"] { #expect(SkillRecorder.isStorable(keys: keys)) }
        for keys in ["a", "shift+a", ""] { #expect(!SkillRecorder.isStorable(keys: keys)) }
    }

    @Test func aStepThatNeededConfirmationIsMarked() async throws {
        desktop.shown = [("AXButton", "Delete")]
        host.approve = true
        #expect(try await record([("click", ["element_id": 1])])?.steps.first?.step.confirm == true)
        desktop.shown = [("AXButton", "OK")]
        #expect(try await record([("click", ["element_id": 1, "risky": true])])?.steps.first?.step.confirm == true)
        #expect(try await record([("click", ["element_id": 1])])?.steps.first?.step.confirm == false)
    }

    @Test func declinedAndFailedActionsAreNotRecorded() async throws {
        desktop.shown = [("AXButton", "Delete")]
        #expect(try await record([("click", ["element_id": 1]), ("click", ["element_id": 9])])?.steps.isEmpty == true)
    }

    @Test func anInterruptingInstructionIsNotRecorded() async throws {
        #expect(try await record([("click", ["element_id": 1])], interrupting: true) == nil)
    }

    @Test func secretsInTheTaskAreMasked() async throws {
        let draft = try #require(try await record([("click", ["element_id": 1])], task: "use password=hunter2hunter2"))
        let skill = try #require(draft.skill(name: draft.task, task: draft.task, names: [:]))
        #expect(!String(decoding: try SkillStore.encode(skill), as: UTF8.self).contains("hunter2"))
    }

    @Test func fillingInParameters() {
        let skill = Skill(name: "n", task: "Send {what} to {who}, keep {this} {", parameters: ["what", "who"], steps: [], created: Date())
        #expect(skill.filledTask(["what": "{who}", "who": "Bob"]) == "Send {who} to Bob, keep {this} {")
        #expect(skill.filledTask(["who": "Bob"]) == "Send {what} to Bob, keep {this} {")
    }

    @Test @MainActor func renaming() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("deepdive-skills-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = SkillStore(folder: folder)
        let skill = Skill(name: "Note", task: "t", parameters: ["p"], steps: [SkillStep(action: .openApp, value: "Notes")], created: Date(timeIntervalSince1970: 1000))
        #expect(first.save(skill))
        #expect(first.save(Skill(name: "Other", task: "t", parameters: [], steps: [], created: Date())))
        // The user gave the file a name of its own in the Finder.
        let file = folder.appendingPathComponent("my note.json")
        try FileManager.default.moveItem(at: folder.appendingPathComponent(skill.id.uuidString + ".json"), to: file)

        let store = SkillStore(folder: folder)
        #expect(store.rename(skill, to: "  Zettel \n"))
        #expect(store.skills.map(\.name) == ["Other", "Zettel"])
        // Only the name changed, in the same file.
        var expected = skill
        expected.name = "Zettel"
        #expect(SkillStore.decode(try Data(contentsOf: file)) == expected)
        let again = SkillStore(folder: folder)
        #expect(again.skills.map(\.name) == ["Other", "Zettel"] && again.unreadable == 0)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)

        #expect(!store.rename(skill, to: " \n"))
        #expect(store.skills.map(\.name) == ["Other", "Zettel"])
        #expect(store.rename(skill, to: String(repeating: "x", count: 200)))
        #expect(store.skills.last?.name.count == Skill.maxNameLength)
        #expect(store.rename(skill, to: "use password=hunter2hunter2"))
        #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("hunter2"))
        // A deleted skill does not come back.
        #expect(store.delete(skill))
        #expect(!store.rename(skill, to: "Back"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test @MainActor func saveLoadAndDelete() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("deepdive-skills-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SkillStore(folder: folder)
        let skill = Skill(name: "Note", task: "t", parameters: [], steps: [SkillStep(action: .openApp, value: "Notes")], created: Date())
        #expect(store.save(skill))
        let file = folder.appendingPathComponent(skill.id.uuidString + ".json")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700)

        // A broken file and one of a later format are counted and left alone.
        let broken = folder.appendingPathComponent("broken.json")
        try Data("{".utf8).write(to: broken)
        var later = skill
        later.format = 2
        later.id = UUID()
        try SkillStore.encode(later).write(to: folder.appendingPathComponent("later.json"))
        let again = SkillStore(folder: folder)
        #expect(again.skills.map(\.name) == ["Note"])
        #expect(again.unreadable == 2)
        #expect(again.delete(again.skills[0]))
        #expect(again.skills.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: broken.path))
    }
}
