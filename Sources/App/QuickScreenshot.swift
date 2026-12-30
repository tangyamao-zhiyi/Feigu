import AppKit
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers

/// One user-initiated still image. No recording session, keystrokes, file or
/// automatic paste. In a multi-display setup only the pointed screen is copied.
@MainActor final class QuickScreenshot {
    private var pending:Task<Void,Never>?

    static func display(at pointer:CGPoint, frames:[CGRect]) -> CGRect? {
        guard let primary = frames.first else { return nil }
        // NSScreen uses a bottom-left origin. Quartz uses the primary top-left.
        for frame in frames {
            let rect = CGRect(x:frame.minX,y:primary.maxY-frame.maxY,width:frame.width,height:frame.height)
            if rect.contains(pointer) { return rect }
        }
        return nil
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }

    func begin(valid:@escaping () -> Bool, finished:@escaping (String)->Void) {
        guard pending == nil, valid() else { return }
        guard #available(macOS 26.0,*) else { finished("当前系统不支持截图"); return }
        guard CGPreflightScreenCaptureAccess() else {
            // Never capture the permission prompt or the settings screen.
            _ = CGRequestScreenCaptureAccess()
            finished("请允许飞咕录制屏幕，回到要截的画面再双击主页键")
            return
        }
        let frames = NSScreen.screens.map(\.frame)
        guard let point = DesktopPointer.location, let rect = Self.display(at:point,frames:frames) else {
            finished("未找到鼠标所在的屏幕，请重试")
            return
        }
        let change = NSPasteboard.general.changeCount
        pending = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.pending = nil } }
            do {
                // Let the previous key hint disappear before taking the shot.
                try await Task.sleep(for:.milliseconds(70))
                guard valid(), NSScreen.screens.map(\.frame) == frames else { return }
                let config = SCScreenshotConfiguration()
                config.showsCursor = false
                config.dynamicRange = .sdr
                let result = try await SCScreenshotManager.captureScreenshot(rect:rect,configuration:config)
                guard !Task.isCancelled, valid() else { return }
                guard let image = result.sdrImage else { finished("截图失败，请重试"); return }
                let png = await Task.detached(priority:.userInitiated) { Self.encode(image) }.value
                guard !Task.isCancelled, valid() else { return }
                guard let png, Self.copy(png,to:.general,ifUnchanged:change) else {
                    finished("截图未复制，请重试")
                    return
                }
                finished("整屏已复制 · 按 ⌘V 粘贴")
            } catch {
                if !Task.isCancelled { finished("截图失败，请检查屏幕录制权限") }
            }
        }
    }

    nonisolated static func encode(_ image:CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else { return nil }
        CGImageDestinationAddImage(dest,image,nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func copy(_ data:Data, to board:NSPasteboard, ifUnchanged change:Int) -> Bool {
        let item = NSPasteboardItem()
        guard !data.isEmpty, item.setData(data,forType:.png), board.changeCount == change else { return false }
        board.clearContents()
        return board.writeObjects([item])
    }
}
