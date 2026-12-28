import CoreGraphics
import Foundation
import Testing
@testable import deepdive

@Suite("Dragging, drawing and forms on a fake desktop")
struct DragAndFormTests {
    private let desktop = FakeBackend()
    private let host = FakeHost()

    /// Runs the calls one per model reply. Returns what was done and what the model was told about the last one.
    private func run(_ calls: [(String, JSON)]) async throws -> (done: [String], told: String) {
        let server = try await MockServer(try calls.map { try toolReply($0.0, $0.1) } + [toolReply("finish", ["summary": "ok"])])
        defer { server.stop() }
        let client = LLMClient(config: LLMConfig(apiKey: "k", baseURL: server.baseURL, model: "m", vision: true, stream: false))
        let agent = Agent(client: client, policy: fakePolicy, host: host, backend: desktop)
        #expect(await agent.run(task: "do it") == .finished)
        let last = try #require(server.requests.last)
        let bodyStart = try #require(last.range(of: "\r\n\r\n")).upperBound
        let sent = try #require(JSON.parse(String(last[bodyStart...])))
        let told = sent["messages"]?.array?.last { $0["role"]?.string == "tool" }?["content"]?.string
        return (desktop.actions.filter { $0 != "ended" }, try #require(told))
    }

    // MARK: Drag

    @Test func anElementIsDraggedOntoAnother() async throws {
        desktop.shown = [("AXRow", "Milk"), ("AXRow", "Bread")]
        #expect(try await run([("drag", ["element_id": 1, "to_element_id": 2])]).done == ["drag 20,20 20,120"])
        #expect(host.asked.isEmpty)
    }

    @Test func aSliderGoesToAFraction() async throws {
        desktop.shown = [("AXSlider", "Volume")]
        #expect(try await run([("drag", ["element_id": 1, "to_fraction": .number(1)])]).done == ["drag 68,20 118,20"])
        let upright = CGRect(x: 0, y: 0, width: 20, height: 116)
        #expect(Agent.sliderPoint(upright, fraction: 0) == CGPoint(x: 10, y: 108))
        #expect(Agent.sliderPoint(upright, fraction: 1) == CGPoint(x: 10, y: 8))
    }

    @Test func wrongDragArgumentsDoNothing() async throws {
        desktop.shown = [("AXRow", "Milk"), ("AXRow", "Bread")]
        for args: JSON in [["element_id": 1], ["element_id": 1, "to_fraction": .number(0.5)],
                           ["element_id": 1, "to_element_id": 2, "to_fraction": .number(0.5)], ["element_id": 1, "to_element_id": 9],
                           ["element_id": 1, "to_element_id": 1]] {
            #expect(try await run([("drag", args)]).done.isEmpty)
        }
    }

    @Test func menusAndKnobsAreNotDragged() async throws {
        desktop.shown = [("AXMenuItem", "Harmless"), ("AXMenuItem", "Other"), ("AXSlider", "Knob")]
        #expect(try await run([("drag", ["element_id": 1, "to_element_id": 2])]).done.isEmpty)
        desktop.sliderWidth = 20
        let (done, told) = try await run([("drag", ["element_id": 3, "to_fraction": .number(1)])])
        #expect(done.isEmpty && told.contains("arrow keys"))
    }

    @Test func droppingOnTheTrashAndInFinderAsks() async throws {
        desktop.shown = [("AXRow", "Mail from Ann"), ("AXRow", "Trash")]
        #expect(try await run([("drag", ["element_id": 1, "to_element_id": 2])]).done.isEmpty)
        desktop.shown = [("AXRow", "Mail from Ann"), ("AXRow", "Bin")]
        #expect(try await run([("drag", ["element_id": 1, "to_element_id": 2])]).done.isEmpty)
        desktop.front = FakeBackend.finder
        desktop.shown = [("AXRow", "a.txt"), ("AXRow", "Documents")]
        #expect(try await run([("drag", ["element_id": 1, "to_element_id": 2])]).done.isEmpty)
        #expect(host.asked.count == 3)
    }

    @Test func aDragNeverStartsOrEndsOnAnotherAppsWindow() async throws {
        desktop.shown = [("AXRow", "Milk"), ("AXRow", "Bread")]
        desktop.pointOwner = FakeBackend.terminal.pid
        #expect(try await run([("drag", ["element_id": 1, "to_element_id": 2])]).done.isEmpty)
    }

    @Test(arguments: ["drag", "fill_form", "draw"])
    func nothingHappensInABlockedApp(_ tool: String) async throws {
        desktop.front = FakeBackend.terminal
        let (done, told) = try await run([(tool, ["element_id": 1, "to_element_id": 1])])
        #expect(done.isEmpty && told.contains("Blocked"))
    }

    // MARK: Draw

    private static let shot = Screenshot(dataURL: "data:image/jpeg;base64,", width: 100, height: 50, scale: 2,
                                         origin: CGPoint(x: 10, y: 20), pid: FakeBackend.notes.pid)
    private static let twoStrokes: JSON = ["strokes": [[[0, 0], [10, 10]], [[100, 50], [50, 0], [0, 50]]]]

    @Test func strokesFollowTheScreenshot() async throws {
        desktop.screen = Self.shot
        let (done, _) = try await run([("screenshot", [:]), ("draw", Self.twoStrokes)])
        #expect(done == ["draw 10,20 30,40", "draw 210,120 110,20 10,120"])
        #expect(host.asked.isEmpty)
    }

    @Test func drawingNeedsAScreenshotAndPointsInsideIt() async throws {
        desktop.screen = Self.shot
        #expect(try await run([("draw", Self.twoStrokes)]).done.isEmpty)
        for bad: JSON in [[], [[[0, 0]]], [[[0, 0], [101, 0]]], [[[0, 0], [1]]], [[[0, 0], [.number(1e300), 0]]]] {
            #expect(try await run([("screenshot", [:]), ("draw", ["strokes": bad])]).done.isEmpty)
        }
    }

    @Test func aStrokeOnARiskyButtonAsks() async throws {
        desktop.screen = Self.shot
        desktop.labelAt = { $0.x == 210 ? "Delete" : "" }
        #expect(try await run([("screenshot", [:]), ("draw", Self.twoStrokes)]).done.isEmpty)
        #expect(host.asked.count == 1 && host.asked[0].contains("Delete"))
    }

    @Test func approvingADrawingDoesNotCoverWhatComesUpLater() async throws {
        desktop.screen = Self.shot
        host.approve = true
        var strokes = Self.twoStrokes.object!
        strokes["risky"] = true
        desktop.whileDragging = { [desktop] in desktop.labelAt = { _ in "Delete board" } }
        #expect(try await run([("screenshot", [:]), ("draw", .object(strokes))]).done.count == 1)
        #expect(host.asked.count == 1)
    }

    @Test func drawingStopsWhenThePageChanges() async throws {
        desktop.front = FakeBackend.safari
        desktop.screen = Screenshot(dataURL: "", width: 100, height: 50, scale: 2, origin: .zero, pid: FakeBackend.safari.pid)
        desktop.pages = [URL(string: "https://example.com/")!]
        desktop.whileDragging = { [desktop] in desktop.pages = [URL(string: "https://other.example/")!] }
        #expect(try await run([("screenshot", [:]), ("draw", Self.twoStrokes)]).done.count == 1)
    }

    @Test func drawingStopsWhenSomethingElseComesUp() async throws {
        desktop.screen = Self.shot
        desktop.whileDragging = { [desktop] in desktop.labelAt = { _ in "Delete board" } }
        let (done, told) = try await run([("screenshot", [:]), ("draw", Self.twoStrokes)])
        #expect(done.count == 1 && told.contains("1 of 2"))
        desktop.actions = []
        desktop.labelAt = { _ in "" }
        desktop.whileDragging = { [desktop] in desktop.front = FakeBackend.safari }
        #expect(try await run([("screenshot", [:]), ("draw", Self.twoStrokes)]).done.count == 1)
    }

    @Test func drawIsOfferedOnlyWithScreenshots() {
        func names(_ vision: Bool) -> [String] { Tools.definitions(vision: vision).compactMap { $0["function"]?["name"]?.string } }
        #expect(names(true).contains("draw") && !names(false).contains("draw"))
        #expect(names(false).contains("drag") && names(false).contains("fill_form"))
    }

    // MARK: Forms

    private static let form: JSON = ["fields": [["element_id": 1, "text": "A"], ["element_id": 2, "text": ""]]]

    @Test func aFormIsFilledAndReadBack() async throws {
        desktop.shown = [("AXTextField", "Name"), ("AXTextArea", "Note")]
        desktop.values = ["1": "A", "2": ""]
        let (done, told) = try await run([("fill_form", Self.form)])
        #expect(done == ["focus 1", "keys cmd+a", "type A", "focus 2", "keys cmd+a", "keys delete"])
        #expect(told.contains("all show"))
        #expect(host.asked.isEmpty)
    }

    @Test func aFieldThatShowsSomethingElseIsReported() async throws {
        desktop.shown = [("AXTextField", "Name"), ("AXTextArea", "Note")]
        desktop.values = ["1": "sk-abcdefghijklmnopqrstuvwx"]
        let (_, told) = try await run([("fill_form", Self.form)])
        #expect(told.contains("[1] now shows \"[REDACTED]\"") && told.contains("[2] can't be read back"))
    }

    @Test func nothingIsTypedWithoutTheFocus() async throws {
        desktop.shown = [("AXTextField", "Name"), ("AXTextArea", "Note")]
        desktop.focusWorks = false
        #expect(try await run([("fill_form", Self.form)]).done == ["focus 1"])
    }

    @Test func aBusyPageGetsAMomentToAnswer() async throws {
        desktop.front = FakeBackend.safari
        desktop.shown = [("AXTextField", "Name"), ("AXTextArea", "Note")]
        desktop.values = ["1": "A", "2": ""]
        desktop.pages = [URL(string: "https://example.com/")!]
        desktop.whileTyping = { [desktop] in desktop.busyReads = 2 }
        #expect(try await run([("fill_form", Self.form)]).told.contains("all show"))
        desktop.whileTyping = { [desktop] in desktop.busyReads = 100 }
        #expect(try await run([("fill_form", Self.form)]).told.contains("1 of 2"))
    }

    @Test func nothingIsTypedIntoAnAppThatCameUpWhileFocusing() async throws {
        desktop.shown = [("AXTextField", "Name"), ("AXTextArea", "Note")]
        desktop.whileFocusing = { [desktop] in desktop.front = FakeBackend.terminal }
        #expect(try await run([("fill_form", Self.form)]).done == ["focus 1"])
    }

    @Test func aFieldIsClickedOnlyWhereItIsNotCovered() async throws {
        desktop.shown = [("AXTextField", "Name"), ("AXTextArea", "Note")]
        desktop.focusWorks = false
        desktop.fieldFrame = CGRect(x: 0, y: 0, width: 20, height: 20)
        #expect(try await run([("fill_form", Self.form)]).told.contains("covered"))
        desktop.roleAt = "AXTextField"
        #expect(try await run([("fill_form", Self.form)]).done == ["focus 1", "focus 1", "click"])
    }

    @Test func whatAFieldContainsStaysOutOfTheLog() {
        let line = Agent.hidingValue("[3] TextField \"Phone\" value=\"555 'x' 1234\" (focused)")
        #expect(LogPrivacy.hideTyped(line).hasPrefix("[3] TextField \"Phone\" value=\""))
        #expect(!LogPrivacy.hideTyped(line).contains("555") && line.hasSuffix("\" (focused)"))
        #expect(Agent.hidingValue("[4] Button \"OK\"") == "[4] Button \"OK\"")
    }

    @Test func passwordFieldsAndOtherElementsAreRefusedBeforeTyping() async throws {
        desktop.shown = [("AXTextField", "Name"), ("AXCheckBox", "Agree")]
        #expect(try await run([("fill_form", Self.form)]).done.isEmpty)
        desktop.shown = [("AXTextField", "Name"), ("AXTextField", "Password")]
        desktop.focused = ElementSummary(role: "AXTextField", subrole: "AXSecureTextField")
        let (done, told) = try await run([("fill_form", Self.form)])
        #expect(done.isEmpty && told.contains("password"))
    }

    @Test func fillingStopsWhenAnotherAppComesToTheFront() async throws {
        desktop.shown = [("AXTextField", "Name"), ("AXTextArea", "Note")]
        desktop.whileTyping = { [desktop] in desktop.front = FakeBackend.safari }
        let (done, told) = try await run([("fill_form", Self.form)])
        #expect(done == ["focus 1", "keys cmd+a", "type A"])
        #expect(told.contains("1 of 2"))
    }

    @Test func aLineBreakNeverSubmitsAOneLineField() async throws {
        desktop.shown = [("AXTextField", "Name"), ("AXTextArea", "Note")]
        let (done, _) = try await run([("fill_form", ["fields": [["element_id": 1, "text": "a\r\nb"], ["element_id": 2, "text": "c\nd"]]])])
        #expect(done == ["focus 1", "keys cmd+a", "type a", "type  ", "type b", "focus 2", "keys cmd+a", "type c", "type \n", "type d"])
    }

    @Test func lineBreaksAndSpacesDoNotCountAsDifferences() {
        #expect(Agent.sameText("a\nb  c ", "a b c"))
        #expect(!Agent.sameText("ab", "a b"))
    }

    // MARK: Mouse events

    private final class Events: @unchecked Sendable { var all: [CGEvent] = [] }

    @Test func aDragPressesOnceAndReleasesAtTheEnd() throws {
        let events = Events()
        try InputController(sink: { events.all.append($0) }).drag(along: [.zero, CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 50)], drops: false)
        let types = events.all.map(\.type)
        #expect(types.filter { $0 == .leftMouseDown }.count == 1 && types.filter { $0 == .leftMouseUp }.count == 1)
        #expect(types.last == .leftMouseUp && events.all.last?.location == CGPoint(x: 100, y: 50))
        #expect(events.all.contains { $0.type == .leftMouseDragged && $0.location == CGPoint(x: 100, y: 0) })
        #expect(types.filter { $0 == .leftMouseDragged }.count == 15)
    }

    @Test func onlySharpTurnsCountAsCorners() {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        #expect(InputController.turnsSharply(.zero, at(10, 0), at(10, 10)))
        #expect(InputController.turnsSharply(.zero, at(10, 0), .zero))
        #expect(!InputController.turnsSharply(.zero, at(10, 0), at(20, 3)))
        #expect(!InputController.turnsSharply(.zero, .zero, at(20, 3)))
    }

    @Test(arguments: [true, false])
    func aStoppedDragReleasesTheButton(_ drops: Bool) async {
        let events = Events()
        // Stops in the middle of the way, however fast the machine is.
        let input = InputController(sink: {
            events.all.append($0)
            if events.all.count == 20 { withUnsafeCurrentTask { $0?.cancel() } }
        })
        let task = Task.detached { try input.drag(along: [.zero, CGPoint(x: 20_000, y: 0)], drops: drops) }
        #expect(await task.result.error is CancellationError)
        #expect(events.all.last?.type == .leftMouseUp && events.all.count < 25)
        // What was picked up goes back; a drawn line ends where it is.
        #expect((events.all.last?.location == .zero) == drops)
    }

    @Test func nothingIsDroppedOnceAnotherAppIsInFront() {
        let events = Events()
        #expect(throws: ToolError.self) {
            try InputController(sink: { events.all.append($0) }).drag(along: [.zero, CGPoint(x: 50, y: 0)], drops: true, stillInFront: { false })
        }
        #expect(events.all.last?.type == .leftMouseUp && events.all.last?.location == .zero)
        #expect(events.all.contains { $0.type == .keyDown && $0.getIntegerValueField(.keyboardEventKeycode) == 53 })
    }

    @Test func aLongStrokeStopsSoonAfterAnotherAppCameToTheFront() {
        let events = Events()
        #expect(throws: ToolError.self) {
            try InputController(sink: { events.all.append($0) }).drag(along: [.zero, CGPoint(x: 5000, y: 0)], drops: false, stillInFront: { false })
        }
        #expect(events.all.count < 15 && events.all.last?.type == .leftMouseUp)
    }
}

private extension Result {
    var error: Failure? { if case .failure(let e) = self { e } else { nil } }
}
