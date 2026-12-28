import AppKit
import ScreenCaptureKit

struct Screenshot {
    let dataURL: String
    let width: Int
    let height: Int
    /// Screen points per image pixel, and the captured window's origin in global coordinates.
    let scale: CGFloat
    let origin: CGPoint
    let pid: pid_t

    func screenPoint(x: Double, y: Double) -> CGPoint {
        CGPoint(x: origin.x + CGFloat(x) * scale, y: origin.y + CGFloat(y) * scale)
    }

    /// The screen point of an image pixel, or nil if it is outside the image.
    func pointInside(x: Double, y: Double) -> CGPoint? {
        guard (0...Double(width)).contains(x), (0...Double(height)).contains(y) else { return nil }
        return screenPoint(x: x, y: y)
    }

    /// Captures only the frontmost app's window (never the rest of the screen, so other apps and
    /// pages can't leak into the image), downscaled to at most `maxWidth` pixels.
    /// The caller must have checked that this app and page are allowed.
    static func captureWindow(pid: pid_t, maxWidth: Int = 1280) async throws -> Screenshot {
        // The system window list is ordered front to back: take this app's frontmost normal window.
        // (Matching by frame alone can't tell apart two windows of the same size.)
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]],
              let front = info.first(where: {
                  ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid
                      && ($0[kCGWindowLayer as String] as? Int) == 0
              }),
              let windowNumber = front[kCGWindowNumber as String] as? Int
        else { throw ToolError("No visible window of the frontmost app to capture") }

        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { Int($0.windowID) == windowNumber }),
              window.owningApplication?.processID == pid
        else { throw ToolError("Could not find the frontmost window to capture") }

        let width = min(maxWidth, Int(window.frame.width.rounded()))
        let height = max(1, Int((window.frame.height * CGFloat(width) / window.frame.width).rounded()))
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.showsCursor = false

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: image)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else {
            throw ToolError("Could not encode screenshot")
        }
        return Screenshot(
            dataURL: "data:image/jpeg;base64," + jpeg.base64EncodedString(),
            width: width, height: height,
            scale: window.frame.width / CGFloat(width),
            origin: window.frame.origin,
            pid: pid)
    }
}
