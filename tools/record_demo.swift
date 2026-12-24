// Records docs/demo.mp4 by driving the real board with synthetic input. Run through tools/record_demo.sh.
// It only ever captures its own window, so it needs no screen-recording permission.
import AppKit

final class FakeEvent: NSEvent {
    var at = CGPoint.zero, dy: CGFloat = 0, mods: NSEvent.ModifierFlags = []
    override var locationInWindow: NSPoint { at }
    override var modifierFlags: NSEvent.ModifierFlags { mods }
    override var scrollingDeltaX: CGFloat { 0 }
    override var scrollingDeltaY: CGFloat { dy }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var clickCount: Int { 1 }
}

typealias CaptureFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
let capture = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: CaptureFn.self)

final class Recorder {
    let window: NSWindow, board: BoardView, out: FileHandle, stills: URL
    let W = 1440, H = 1000
    let cursor = CALayer(), caption = CATextLayer()
    var recording = true
    var mouse = CGPoint(x: 900, y: 120)
    lazy var ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

    init(out: FileHandle, stills: URL) {
        self.out = out; self.stills = stills
        window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1200, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = NSColor(white: 0.11, alpha: 1)
        board = BoardView(frame: window.contentLayoutRect)
        board.autoresizingMask = [.width, .height]
        window.contentView = board
        window.orderBack(nil)
        let img = NSCursor.arrow.image
        cursor.contents = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
        cursor.bounds = CGRect(origin: .zero, size: CGSize(width: img.size.width * 1.4, height: img.size.height * 1.4))
        let hot = NSCursor.arrow.hotSpot
        cursor.anchorPoint = CGPoint(x: hot.x / img.size.width, y: 1 - hot.y / img.size.height)
        caption.font = NSFont.systemFont(ofSize: 20, weight: .semibold); caption.fontSize = 20
        caption.foregroundColor = .white; caption.backgroundColor = CGColor(gray: 0, alpha: 0.8)
        caption.cornerRadius = 10; caption.alignmentMode = .center; caption.contentsScale = 2; caption.isHidden = true
        for l in [cursor, caption] { l.zPosition = 1000; l.actions = noActions; board.layer!.addSublayer(l) }
    }

    func say(_ s: String?) {
        instant {
            caption.isHidden = s == nil
            guard let s else { return }
            let w = ceil((s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 20, weight: .semibold)]).width) + 36
            caption.string = s
            caption.frame = CGRect(x: board.bounds.midX - w / 2, y: 58, width: w, height: 32)
        }
    }

    func grab() -> CGImage? {
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        return capture(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue()   // this window only, without its shadow
    }
    func frame() {
        guard recording else { return }
        instant { cursor.position = mouse }
        guard let img = grab() else { fatalError("could not capture the window") }
        ctx.setFillColor(CGColor(srgbRed: 0.82, green: 0.80, blue: 0.77, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let w = CGFloat(W) - 120, h = w * CGFloat(img.height) / CGFloat(img.width)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 36, color: CGColor(gray: 0, alpha: 0.45))
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 60, y: (CGFloat(H) - h) / 2, width: w, height: h))
        ctx.restoreGState()
        try! out.write(contentsOf: Data(bytesNoCopy: ctx.data!, count: W * H * 4, deallocator: .none))
    }
    func hold(_ seconds: Double) { for _ in 0 ..< Int(seconds * 30) { frame() } }
    func still(_ name: String) {
        say(nil)
        instant { cursor.isHidden = true }
        for _ in 0 ..< 80 { _ = grab() }   // let toasts fade
        try! Img.png(grab()!)!.write(to: stills.appendingPathComponent(name))
        instant { cursor.isHidden = false }
    }
    func event(_ mods: NSEvent.ModifierFlags = [], dy: CGFloat = 0) -> FakeEvent {
        let e = FakeEvent(); e.at = mouse; e.mods = mods; e.dy = dy; return e
    }
    func move(to p: CGPoint, _ seconds: Double = 0.6, dragging: Bool = false) {
        let from = mouse, n = max(1, Int(seconds * 30))
        for i in 1 ... n {
            let t = Double(i) / Double(n), k = t * t * (3 - 2 * t)
            mouse = CGPoint(x: from.x + (p.x - from.x) * k, y: from.y + (p.y - from.y) * k)
            if dragging { board.mouseDragged(with: event()) }
            frame()
        }
    }
    func drag(to p: CGPoint, _ seconds: Double = 0.9) {
        board.mouseDown(with: event()); hold(0.1); move(to: p, seconds, dragging: true); board.mouseUp(with: event()); hold(0.2)
    }
    func click() { board.mouseDown(with: event()); board.mouseUp(with: event()); hold(0.25) }
    func zoom(_ factor: Double, _ seconds: Double = 1) {
        let n = Int(seconds * 30)
        for _ in 0 ..< n { board.scrollWheel(with: event(.command, dy: log(factor) / Double(n) / 0.006)); frame() }
    }
    /// Where an item's center is on screen right now.
    func center(_ i: Item) -> CGPoint { let r = i.layer.superlayer!.convert(i.layer.frame, to: board.layer!); return CGPoint(x: r.midX, y: r.midY) }
    func rect(_ i: Item) -> CGRect { i.layer.superlayer!.convert(i.layer.frame, to: board.layer!) }

    func run(images: [URL]) {
        hold(1.2)
        say("Drop in images from Finder or your browser")
        move(to: CGPoint(x: 600, y: 420))
        board.loadFiles(images, at: CGPoint(x: 600, y: 400))
        while board.items.count < images.count || board.items.contains(where: { $0.image == nil }) { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        board.fitAll(nil)
        hold(1.8)
        func item(_ name: String) -> Item { board.items.first { $0.blob.source == name }! }
        let wave = item("great-wave.jpg"), irises = item("irises.jpg"), venice = item("venice.jpg")
        mouse = CGPoint(x: 1185, y: 20); click()

        say("Pinch or ⌘-scroll to zoom")
        move(to: center(wave)); zoom(4.5, 1.2); hold(0.6); zoom(1 / 4.5, 1)
        say("Drag to move, pull a corner to resize")
        move(to: center(irises)); drag(to: CGPoint(x: 1040, y: 250))
        let r = rect(irises)
        move(to: CGPoint(x: r.minX, y: r.maxY), 0.5); drag(to: CGPoint(x: r.minX - 90, y: r.maxY + 70))
        move(to: center(venice)); click()
        say("H  flips"); board.flip(nil); hold(0.9)
        say("G  checks values in grayscale"); board.toggleGray(nil); hold(1.1); board.toggleGray(nil); board.flip(nil)
        say("A  tidies everything up")
        mouse = CGPoint(x: 1185, y: 20); click()
        board.arrange(nil); board.fitAll(nil); hold(1.4)
        say("⌘S  saves a folder that people and AI can read")
        board.fileURL = stills.appendingPathComponent("Demo.refb")
        _ = board.saveBoard(silent: false)
        hold(1.8)
        try! out.close()
        recording = false
        still("mac-board.png")
        mouse = center(wave); click(); mouse = center(wave)
        board.toggleGray(nil)
        still("mac-selection.png")
    }
}

let args = CommandLine.arguments   // <stills folder> <images...>, raw frames go to stdout
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
app.appearance = NSAppearance(named: .darkAqua)
Recorder(out: .standardOutput, stills: URL(fileURLWithPath: args[1])).run(images: args.dropFirst(2).map { URL(fileURLWithPath: $0) })
