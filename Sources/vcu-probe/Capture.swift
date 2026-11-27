import AppKit
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers

@MainActor func captureDisplay(_ id: CGDirectDisplayID, output: URL) async -> JSON {
    let start = now()
    var stage = "SCShareableContent"
    do {
        guard CGPreflightScreenCaptureAccess() else { throw Failure("Screen Recording preflight denied") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw Failure("Display ID absent from SCShareableContent") }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = max(1, Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded()))
        config.height = max(1, Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded()))
        config.showsCursor = false
        stage = "SCScreenshotManager.captureImage"
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw Failure("Cannot create PNG destination") }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failure("PNG encoding failed") }
        stage = "write PNG"
        try (data as Data).write(to: output, options: .atomic)
        return ["status": "ok", "displayID": id, "width": image.width, "height": image.height, "path": output.path,
                "captureMs": elapsed(start)]
    } catch {
        let e = error as NSError
        return ["status": "error", "displayID": id, "stage": stage, "domain": e.domain, "code": e.code,
                "error": e.localizedDescription, "ms": elapsed(start)]
    }
}

@MainActor func capture(_ id: CGWindowID, output: URL?) async -> JSON {
    let start = now()
    var result: JSON = ["windowID": id, "CGWindowListCreateImage": "unavailable in macOS 15+ SDK target"]
    var step = "SCShareableContent"
    do {
        // ScreenCaptureKit can initiate a TCC request. Keep this probe noninteractive.
        guard CGPreflightScreenCaptureAccess() else { throw Failure("Screen Recording preflight denied") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        result["enumerateMs"] = elapsed(start)
        guard let win = content.windows.first(where: { $0.windowID == id }) else {
            throw Failure("Window ID absent from SCShareableContent")
        }
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded()))
        config.height = max(1, Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded()))
        config.showsCursor = false
        step = "SCScreenshotManager.captureImage"
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        result["width"] = image.width
        result["height"] = image.height
        if let output {
            step = "write PNG"
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
            else { throw Failure("Cannot create PNG destination") }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { throw Failure("PNG encoding failed") }
            try (data as Data).write(to: output, options: .atomic)
        }
        result["status"] = "ok"
    } catch {
        let e = error as NSError
        result.merge(["status": "error", "stage": step, "domain": e.domain, "code": e.code,
                      "error": e.localizedDescription]) { _, new in new }
    }
    result["ms"] = elapsed(start)
    return result
}
