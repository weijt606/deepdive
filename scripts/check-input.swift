import AppKit
import WebKit

// Run with scripts/check-input.sh. `check-input page` shows a web page in a window; `check-input` starts that
// and operates it with the real agent actions, real accessibility calls and real mouse and keyboard events.

let html = """
<!doctype html><meta charset=utf-8><title>Check</title>
<style>body{font:16px sans-serif;margin:10px} li{padding:6px;width:200px;background:#eee;margin:4px}
canvas{border:1px solid #000;display:block} input{margin:4px}</style>
<label>Name <input id=name></label> <label>City <input id=city value="old text"></label>
<label>Phone <input id=phone></label> <label>Secret <input id=pw type=password></label><br>
<label>Volume <input id=vol type=range min=0 max=100 value=50 style="width:300px"></label>
<ul id=list><li draggable=true>Milk</li><li draggable=true>Bread</li><li draggable=true>Eggs</li></ul>
<canvas id=c width=500 height=240></canvas>
<script>
const $ = id => document.getElementById(id), state = {typed: {}, corners: 0, downs: 0, ups: 0, order: ''};
const send = () => webkit.messageHandlers.state.postMessage(JSON.stringify(Object.assign(state, {volume: +$('vol').value})));
for (const id of ['name', 'city', 'phone', 'pw']) $(id).oninput = e => {
  if (id === 'phone') e.target.value = e.target.value.replace(/(\\d{3})(?=\\d)/g, '$1-').replace(/--/g, '-');
  state.typed[id] = e.target.value; send();
};
$('vol').oninput = send;
let dragged;
for (const li of document.querySelectorAll('li')) {
  li.ondragend = () => { state.ended = true; send(); };
  li.ondragstart = e => { state.picked = true; dragged = li; e.dataTransfer.setData('text', li.textContent); };
  li.ondragover = e => e.preventDefault();
  li.ondrop = e => { e.preventDefault(); li.after(dragged); state.drops = (state.drops || 0) + 1; state.order = [...document.querySelectorAll('li')].map(x => x.textContent).join(); send(); };
}
// Like many drawing apps, look at the mouse only once per frame.
const c = $('c'), g = c.getContext('2d'); let down = false, at = null, last = null; g.lineWidth = 3;
const corners = [[100, 40], [300, 40], [300, 200], [100, 200]];
c.onmousedown = e => { down = true; last = at = [e.offsetX, e.offsetY]; state.downs++; };
c.onmousemove = e => { at = [e.offsetX, e.offsetY]; };
addEventListener('mouseup', () => { if (down) { down = false; state.ups++; send(); } });
const near = p => { const d = g.getImageData(p[0] - 5, p[1] - 5, 10, 10).data; for (let i = 3; i < d.length; i += 4) if (d[i]) return true; return false; };
(function frame() {
  if (at && last && (at[0] !== last[0] || at[1] !== last[1])) {
    g.beginPath(); g.moveTo(...last); g.lineTo(...at); g.stroke(); last = at;
    const n = corners.filter(near).length; if (n !== state.corners) { state.corners = n; send(); }
  }
  requestAnimationFrame(frame);
})();
const r = c.getBoundingClientRect(); state.canvas = [r.left, r.top]; send();
</script>
"""

final class Page: NSObject, NSApplicationDelegate, WKScriptMessageHandler {
    let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)

    func applicationDidFinishLaunching(_ note: Notification) {
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "state")
        let view = WKWebView(frame: window.contentLayoutRect, configuration: config)
        window.contentView = view
        window.title = "Check"
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        view.loadHTMLString(html, baseURL: URL(string: "https://example.com/"))
    }

    /// The page's state goes to the parent process, one JSON line per change.
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        print(message.body as? String ?? "")
        fflush(stdout)
    }
}

final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var state: JSON = [:]
    private var rest = ""
    func add(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        rest += String(decoding: data, as: UTF8.self)
        while let end = rest.firstIndex(of: "\n") {
            if let new = JSON.parse(String(rest[..<end])) { state = new }
            rest = String(rest[rest.index(after: end)...])
        }
    }
    var latest: JSON { lock.lock(); defer { lock.unlock() }; return state }
}

final class Host: AgentHost {
    func log(_ kind: LogKind, _ text: String) { print("   \(kind): \(text.filter { $0 != LogPrivacy.marker })") }
    func showThought(_ text: String) {}
    func confirm(_ what: String) async -> Bool { print("   asked: \(what)"); return false }
    func ask(_ question: String) async -> String? { nil }
}

func operate() async throws -> Bool {
    print("Accessibility: \(AXIsProcessTrusted()), screen capture: \(CGPreflightScreenCaptureAccess())")
    let page = Process(), pipe = Pipe(), lines = Lines(), host = Host()
    page.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    page.arguments = ["page"]
    page.standardOutput = pipe
    pipe.fileHandleForReading.readabilityHandler = { lines.add($0.availableData) }
    try page.run()
    defer { page.terminate() }
    for _ in 0..<100 where lines.latest["canvas"] == nil { try await Task.sleep(nanoseconds: 100_000_000) }
    try await Task.sleep(nanoseconds: 1_000_000_000)

    let policy = Policy(blockedBundleIDs: [], blockedBundlePrefixes: [], blockedNameWords: [], blockedDomains: [])
    let backend = MacBackend(policy: policy)
    let config = LLMConfig(apiKey: "none", baseURL: URL(string: "https://example.com")!, model: "none", vision: true)
    let agent = Agent(client: LLMClient(config: config), policy: policy, host: host, backend: backend)
    var good = true
    func check(_ name: String, _ ok: Bool, _ detail: Any) {
        print("\(ok ? "ok" : "FAILED"): \(name)  \(ok ? "" : "\(detail)")")
        if !ok { good = false }
    }
    func look() async -> String { try? await Task.sleep(nanoseconds: 300_000_000); return await agent.readScreen().text }
    func id(_ role: String, _ label: String) -> JSON {
        backend.elements.values.first { $0.role == role && $0.label.contains(label) }.map { .number(Double($0.id)) } ?? .null
    }
    func act(_ name: String, _ args: JSON) async -> String {
        let started = Date()
        let outcome = await agent.execute(name: name, args: args)
        print("   \(name) took \(Int(Date().timeIntervalSince(started) * 1000)) ms: \(outcome.text)")
        try? await Task.sleep(nanoseconds: 300_000_000)
        return outcome.text
    }

    // WebKit builds the page's accessibility tree only once something reads it.
    for _ in 0..<20 {
        _ = await look()
        if id("AXTextField", "Name") != .null { break }
    }
    print(await look())
    var told = await act("fill_form", ["fields": [
        ["element_id": id("AXTextField", "Name"), "text": "Ada 小红"], ["element_id": id("AXTextField", "City"), "text": "Wien"],
    ]])
    var typed = lines.latest["typed"]
    check("the page got both texts", typed?["name"]?.string == "Ada 小红" && typed?["city"]?.string == "Wien", lines.latest)
    check("both are confirmed", told.contains("all show"), told)

    _ = await look()
    told = await act("fill_form", ["fields": [["element_id": id("AXTextField", "Phone"), "text": "123456"]]])
    check("a reformatted text is reported", told.contains("now shows"), told)

    _ = await look()
    told = await act("fill_form", ["fields": [["element_id": id("AXTextField", "Secret"), "text": "x"]]])
    typed = lines.latest["typed"]
    check("a password field is refused", told.contains("password field") && typed?["pw"] == nil, told)

    for fraction in [0.8, 0.1] {
        _ = await look()
        _ = await act("drag", ["element_id": id("AXSlider", "Volume"), "to_fraction": .number(fraction)])
        let volume = lines.latest["volume"]?.double ?? -1
        check("the slider goes to \(fraction)", abs(volume - fraction * 100) <= 3, volume)
    }

    _ = await look()
    _ = await act("drag", ["element_id": id("AXStaticText", "Milk"), "to_element_id": id("AXStaticText", "Eggs")])
    check("an item is dropped on another", lines.latest["order"]?.string == "Bread,Eggs,Milk", lines.latest)

    // The page's frame on the screen, from a known element: the canvas itself may not be readable.
    _ = await look()
    guard let web = webArea(pid: page.processIdentifier), let at = lines.latest["canvas"]?.array?.compactMap(\.double), at.count == 2 else {
        check("the canvas is found", false, lines.latest)
        return false
    }
    let square = [(100, 40), (300, 40), (300, 200), (100, 200), (100, 40)].map { CGPoint(x: web.minX + at[0] + $0.0 + 1, y: web.minY + at[1] + $0.1 + 1) }
    if backend.canCaptureScreen {
        let shot = try await backend.captureWindow(pid: page.processIdentifier)
        _ = await agent.execute(name: "screenshot", args: [:])
        let points = square.map { JSON.array([.number(Double(($0.x - shot.origin.x) / shot.scale)), .number(Double(($0.y - shot.origin.y) / shot.scale))]) }
        _ = await act("draw", ["strokes": [.array(points)]])
    } else {
        print("   No screen capture here: drawing without a screenshot")
        try backend.drag(along: square, drops: false, stillInFront: { true })
        try await Task.sleep(nanoseconds: 300_000_000)
    }
    let s = lines.latest
    check("a square is drawn with all its corners, in one stroke", s["corners"]?.int == 4 && s["downs"]?.int == 1 && s["ups"]?.int == 1, s)
    return good
}

func webArea(pid: pid_t) -> CGRect? {
    var queue = [AXUIElementCreateApplication(pid)]
    for _ in 0..<500 {
        guard !queue.isEmpty else { return nil }
        let el = queue.removeFirst()
        if ScreenReader.copyString(el, kAXRoleAttribute) == "AXWebArea" { return ScreenReader.frame(of: el) }
        queue += ScreenReader.copyElements(el, kAXChildrenAttribute)
    }
    return nil
}

if CommandLine.arguments.dropFirst().first == "page" {
    let app = NSApplication.shared
    let page = Page()
    app.setActivationPolicy(.regular)
    app.delegate = page
    app.run()
} else {
    Task.detached {
        let good = (try? await operate()) ?? false
        print(good ? "All input checks passed" : "Some input checks failed")
        exit(good ? 0 : 1)
    }
    dispatchMain()
}
