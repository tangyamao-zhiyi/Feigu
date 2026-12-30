import AppKit

// No capture, permission request, or general pasteboard access in this test.
enum DesktopPointer { static var location:CGPoint? { nil } }

@main struct ScreenshotTests {
    @MainActor static func main() {
        let primary = CGRect(x:0,y:0,width:1920,height:1080)
        let frames = [primary,CGRect(x:-1440,y:180,width:1440,height:900),
                      CGRect(x:0,y:1080,width:1280,height:720)]
        precondition(QuickScreenshot.display(at:CGPoint(x:1919,y:1079),frames:frames) == primary)
        precondition(QuickScreenshot.display(at:CGPoint(x:-10,y:720),frames:frames) ==
                     CGRect(x:-1440,y:0,width:1440,height:900))
        precondition(QuickScreenshot.display(at:CGPoint(x:640,y:-20),frames:frames) ==
                     CGRect(x:0,y:-720,width:1280,height:720))
        precondition(QuickScreenshot.display(at:CGPoint(x:-4,y:1000),frames:frames) == nil)
        print("PASS full display under the pointer, including negative origins and gaps")

        let context = CGContext(data:nil,width:96,height:54,bitsPerComponent:8,bytesPerRow:0,
                                space:CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red:0.1,green:0.4,blue:1,alpha:1)
        context.fill(CGRect(x:0,y:0,width:96,height:54))
        let png = QuickScreenshot.encode(context.makeImage()!)!
        let decoded = NSBitmapImageRep(data:png)!
        precondition(decoded.pixelsWide == 96 && decoded.pixelsHigh == 54)
        print("PASS synthetic full-screen image encoded as PNG")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        guard board.setString("original copy",forType:.string) else {
            print("SKIP private pasteboard service unavailable")
            return
        }
        precondition(QuickScreenshot.copy(png,to:board,ifUnchanged:board.changeCount))
        let rep = NSBitmapImageRep(data:board.data(forType:.png)!)!
        precondition(rep.pixelsWide == 96 && rep.pixelsHigh == 54)
        let previous = board.changeCount
        board.clearContents()
        board.setString("newer copy",forType:.string)
        precondition(!QuickScreenshot.copy(png,to:board,ifUnchanged:previous))
        precondition(board.string(forType:.string) == "newer copy")
        print("PASS PNG round trip on a private pasteboard, preserving a newer copy")
    }
}
