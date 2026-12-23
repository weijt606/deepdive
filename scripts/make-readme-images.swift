// Draws the README illustrations in English and Chinese from the app's UI snapshots:
//   assets/how-it-works.{en,zh}.png       what DeepDive reads and what the model decides
//   assets/app-at-a-glance.{en,zh}.png    the API settings panel and the status bar states
// Run from the repository root:
//   for l in en zh; do DEEPDIVE_UI_LANG=$l DEEPDIVE_SNAPSHOTS=/tmp/deepdive-ui/$l swift test --filter SnapshotTests; done
//   swift scripts/make-readme-images.swift /tmp/deepdive-ui
// The window and status bar pictures are the real SwiftUI views rendered with sample data.
// The committed PNGs were reduced to 256 colours afterwards (about 1.1 MB to 0.45 MB each), for example:
//   ffmpeg -i in.png -vf "split[a][b];[a]palettegen=stats_mode=full[p];[b][p]paletteuse=dither=sierra2_4a" out.png
import AppKit

guard CommandLine.arguments.count == 2 else {
    print("usage: swift scripts/make-readme-images.swift <folder with en/ and zh/ snapshots>")
    exit(2)
}
/// The snapshots in the language of the picture being drawn.
var snapshots = ""
let output = "assets/"

struct Text {
    let howTitle, howSubtitle, you, reads, decides, task, youNote1, youNote2: String
    let tree: [String]
    let blocked: String
    let actions: [String]
    let loop, risky, models: String
    let glanceTitle, glanceSubtitle, setupSteps: String
    let states: [String]
    let stop: String
}

let en = Text(
    howTitle: "How it works",
    howSubtitle: "DeepDive reads the interface from the macOS Accessibility API instead of screenshots, so each step sends little and runs fast",
    you: "① You say", reads: "② What DeepDive reads", decides: "③ What the model decides",
    task: "Open Notes and write \"Buy milk tomorrow\"",
    youNote1: "Type it, or speak it: speech is recognized on your Mac",
    youNote2: "Hold right Option to talk,\nlet go to start",
    tree: ["Frontmost app: Notes", "[61] SearchField \"Search\"", "[76] Button \"New Note\"", "[62] TextArea  (focused)", "[80] Button \"Share\"", "…"],
    blocked: "Blocked apps are never read or sent to the model",
    actions: ["→ click [76]", "→ type into [62]", "→ done ✓"],
    loop: "Reads the screen again after every step, once the interface settles",
    risky: "Sending, deleting and paying wait for your confirmation",
    models: "DeepSeek, or any model with an OpenAI-compatible API",
    glanceTitle: "Set up in a minute, stay in control",
    glanceSubtitle: "Add your API key in the app. Every step shows on screen, and you can stop at any time",
    setupSteps: "Provider → API key → test → save; the key stays in your Keychain",
    states: ["Hold to talk: words appear as you speak", "Every step, as it happens", "Risky actions wait for you", "The result, when it is done"],
    stop: "⌃⌥Esc  stop at any time")

let zh = Text(
    howTitle: "它是怎么工作的",
    howSubtitle: "不看截图，而是读 macOS 辅助功能接口给出的界面结构：发给模型的内容少，每一步都快",
    you: "① 你说", reads: "② DeepDive 读到的界面", decides: "③ 模型决定的动作",
    task: "打开备忘录，新建一条笔记，写上明天买牛奶",
    youNote1: "打字也行；语音在本机识别",
    youNote2: "按住右 Option 说话\n松开即开始执行",
    tree: ["当前应用：Notes", "[61] SearchField \"搜索\"", "[76] Button \"New Note\"", "[62] TextArea  (焦点)", "[80] Button \"共享\"", "…"],
    blocked: "黑名单里的应用一律不读、不发给模型",
    actions: ["→ 点击 [76]", "→ 在 [62] 输入「明天买牛奶」", "→ 完成 ✓"],
    loop: "每做一步就重新读一次界面，\n等界面稳定再决定下一步",
    risky: "删除、发送、付款这类操作，\n会先弹窗请你确认",
    models: "DeepSeek，或任何兼容 OpenAI 接口的模型",
    glanceTitle: "打开就能用，也管得住",
    glanceSubtitle: "在应用里填好 API key 就能开始；执行过程随时看得见、停得下",
    setupSteps: "选服务商 → 粘贴 key → 测试连接 → 保存（key 存在系统钥匙串里）",
    states: ["按住说话，边说边出字", "每一步在做什么，一目了然", "危险操作，先停下来问你", "做完了告诉你结果"],
    stop: "⌃⌥Esc  随时停止")

func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: a)
}
func image(_ name: String) -> NSImage {
    guard let image = NSImage(contentsOfFile: snapshots + name) else {
        print("missing \(snapshots + name): render the snapshots first (see the top of this file)")
        exit(1)
    }
    return image
}
func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }
func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .monospacedSystemFont(ofSize: size, weight: weight) }

let teal = hex(0x2dd4bf), white = hex(0xf8fafc), muted = hex(0x94a3b8), dim = hex(0x64748b), amber = hex(0xfbbf24)

/// A 1600 x 900 drawing surface with a top-left origin.
final class Canvas {
    let width: CGFloat = 1600, height: CGFloat = 900
    let rep: NSBitmapImageRep

    init() {
        rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width), pixelsHigh: Int(height), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
        ctx.translateBy(x: 0, y: height)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let gradient = NSGradient(colors: [hex(0x042f2e), hex(0x0b1a2e), hex(0x0b1220)], atLocations: [0, 0.55, 1], colorSpace: .sRGB)!
        gradient.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -60)
        let glow = NSGradient(colors: [hex(0x14b8a6, 0.22), hex(0x14b8a6, 0)])!
        let centre = NSPoint(x: width * 0.78, y: height * 0.25)
        glow.draw(fromCenter: centre, radius: 0, toCenter: centre, radius: width * 0.45, options: [])
    }

    func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor, width: CGFloat = 1400) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = font.pointSize * 0.25
        let attributed = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
        let bounds = attributed.boundingRect(with: NSSize(width: width, height: 2000), options: [.usesLineFragmentOrigin])
        attributed.draw(with: NSRect(x: x, y: y, width: width, height: bounds.height), options: [.usesLineFragmentOrigin])
    }

    func box(_ rect: NSRect, _ radius: CGFloat, fill: NSColor, stroke: NSColor? = nil) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        if let stroke {
            stroke.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
    }

    func shadow(_ rect: NSRect, _ radius: CGFloat, blur: CGFloat, offset: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = blur
        shadow.shadowOffset = NSSize(width: 0, height: -offset)
        shadow.set()
        NSColor.black.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    func picture(_ image: NSImage, in rect: NSRect, radius: CGFloat, from source: NSRect = .zero) {
        shadow(rect, radius, blur: 50, offset: 18)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        image.draw(in: rect, from: source, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        NSGraphicsContext.restoreGraphicsState()
        hex(0xffffff, 0.14).setStroke()
        NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius).stroke()
    }

    /// A window with a title bar and traffic lights; `rect` is the content area below the title bar.
    func window(_ image: NSImage, in rect: NSRect, title: String) {
        let bar: CGFloat = 52
        let frame = NSRect(x: rect.minX, y: rect.minY - bar, width: rect.width, height: rect.height + bar)
        shadow(frame, 22, blur: 60, offset: 24)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: frame, xRadius: 22, yRadius: 22).addClip()
        hex(0xececec).setFill()
        NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: bar).fill()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        NSGraphicsContext.restoreGraphicsState()
        for (i, color) in [0xff5f57, 0xfebc2e, 0x28c840].enumerated() {
            hex(UInt32(color)).setFill()
            NSBezierPath(ovalIn: NSRect(x: frame.minX + 22 + CGFloat(i) * 26, y: frame.minY + 19, width: 15, height: 15)).fill()
        }
        let titleFont = font(19, .semibold)
        let titleWidth = (title as NSString).size(withAttributes: [.font: titleFont]).width
        text(title, frame.midX - titleWidth / 2, frame.minY + 14, titleFont, hex(0x4a4a4a))
    }

    func arrow(_ x: CGFloat, _ y: CGFloat) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: y))
        path.line(to: NSPoint(x: x + 44, y: y))
        path.move(to: NSPoint(x: x + 30, y: y - 12))
        path.line(to: NSPoint(x: x + 44, y: y))
        path.line(to: NSPoint(x: x + 30, y: y + 12))
        teal.setStroke()
        path.lineWidth = 4
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    func save(_ name: String) {
        NSGraphicsContext.current?.flushGraphics()
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output + name))
        print("wrote", output + name)
    }
}

/// The dark pill inside a status bar snapshot, in image points (bottom-left origin) for NSImage.draw(from:).
func pill(_ name: String) -> NSRect {
    let rep = NSBitmapImageRep(data: try! Data(contentsOf: URL(fileURLWithPath: snapshots + name)))!
    var minX = rep.pixelsWide, maxX = 0, minY = rep.pixelsHigh, maxY = 0
    for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide {
            let c = rep.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
            if c.redComponent + c.greenComponent + c.blueComponent < 0.6 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
    }
    let scale = CGFloat(rep.pixelsWide) / rep.size.width
    return NSRect(x: CGFloat(minX) / scale, y: CGFloat(rep.pixelsHigh - 1 - maxY) / scale,
                  width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
}

func howItWorks(_ t: Text, _ lang: String) {
    let c = Canvas()
    c.text(t.howTitle, 96, 78, font(54, .bold), white)
    c.text(t.howSubtitle, 98, 158, font(25), muted)

    let top: CGFloat = 250, columnWidth: CGFloat = 440, columnHeight: CGFloat = 520
    let xs: [CGFloat] = [96, 580, 1064]
    for (i, (x, heading)) in zip(xs, [t.you, t.reads, t.decides]).enumerated() {
        c.box(NSRect(x: x, y: top, width: columnWidth, height: columnHeight), 24,
              fill: hex(0x0f172a, 0.72), stroke: hex(0x2dd4bf, i == 1 ? 0.55 : 0.22))
        c.text(heading, x + 32, top + 28, font(27, .semibold), teal)
    }

    c.box(NSRect(x: 128, y: top + 100, width: 376, height: 130), 22, fill: hex(0x3b82f6))
    c.text(t.task, 152, top + 122, font(27, .medium), .white, width: 330)
    c.text(t.youNote1, 130, top + 260, font(22), muted, width: 370)
    c.text(t.youNote2, 130, top + 350, font(24), white, width: 370)

    var y = top + 104
    for (i, line) in t.tree.enumerated() {
        c.text(line, 612, y, mono(23, .medium), i == 0 ? white : (i == 2 || i == 3) ? teal : i == 5 ? dim : muted)
        y += 50
    }
    c.text(t.blocked, 612, top + 440, font(21), muted, width: 400)

    y = top + 104
    for line in t.actions {
        c.text(line, 1096, y, mono(24, .semibold), white, width: 400)
        y += 64
    }
    c.text(t.loop, 1096, top + 330, font(23), muted, width: 400)
    c.text(t.risky, 1096, top + 420, font(23), amber, width: 400)

    c.arrow(536, top + columnHeight / 2)
    c.arrow(1020, top + columnHeight / 2)
    c.text(t.models, 98, 812, font(22), dim)
    c.save("how-it-works.\(lang).png")
}

func appAtAGlance(_ t: Text, _ lang: String) {
    let c = Canvas()
    c.text(t.glanceTitle, 96, 78, font(54, .bold), white)
    c.text(t.glanceSubtitle, 98, 158, font(25), muted)

    let settings = image("6-settings-first-run.png")
    let width: CGFloat = 600, height = width * 870 / 1000
    c.window(settings, in: NSRect(x: 96, y: 300, width: width, height: height), title: "DeepDive")
    c.text(t.setupSteps, 98, 300 + height + 22, font(22), muted, width: 740)

    var y: CGFloat = 236
    let x: CGFloat = 760
    let bars = ["hud-listening.png", "hud-acting.png", "hud-waiting.png", "hud-done.png"].map { ($0, pill($0)) }
    // One scale for all, so that the widest bar ends before the right margin.
    let scale = min(0.9, (1600 - 64 - x) / 2 / bars.map(\.1.width).max()!)
    for ((file, source), caption) in zip(bars, t.states) {
        c.picture(image(file), in: NSRect(x: x, y: y, width: source.width * 2 * scale, height: source.height * 2 * scale),
                  radius: source.height * scale, from: source)
        c.text(caption, x + 4, y + source.height * 2 * scale + 8, font(22), muted, width: 680)
        y += 140
    }
    c.box(NSRect(x: x, y: y + 6, width: 500, height: 58), 16, fill: hex(0xffffff, 0.06), stroke: hex(0xffffff, 0.16))
    c.text(t.stop, x + 24, y + 18, mono(23, .semibold), white)
    c.save("app-at-a-glance.\(lang).png")
}

_ = NSApplication.shared
for (text, lang) in [(en, "en"), (zh, "zh")] {
    snapshots = CommandLine.arguments[1] + "/\(lang)/"
    howItWorks(text, lang)
    appAtAGlance(text, lang)
}
