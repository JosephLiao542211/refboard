import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var board: BoardView!
    var pending: [URL] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 750),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = NSColor(white: 0.11, alpha: 1)
        window.minSize = NSSize(width: 160, height: 120)
        window.isReleasedWhenClosed = false
        window.delegate = self
        board = BoardView(frame: window.contentLayoutRect)
        board.autoresizingMask = [.width, .height]
        window.contentView = board
        window.center()
        window.setFrameAutosaveName("RefBoardMain")
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(board)
        NSApp.mainMenu = buildMenu()

        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }.map { URL(fileURLWithPath: $0) }
        open(pending + args)
        pending = []
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ app: NSApplication, open urls: [URL]) {
        if board == nil { pending += urls } else { open(urls) }
    }

    private func open(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let b = urls.first(where: { $0.pathExtension.lowercased() == "refb" }) {
            if board.confirmDiscard() { board.openFile(b) }
        } else {
            board.loadFiles(urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        board.confirmDiscard() ? .terminateNow : .terminateCancel
    }
    func windowShouldClose(_ s: NSWindow) -> Bool { NSApp.terminate(nil); return false }

    @objc func snapLeft(_ s: Any?) { snap(left: true) }
    @objc func snapRight(_ s: Any?) { snap(left: false) }
    private func snap(left: Bool) {
        guard let v = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let w = (v.width / 2).rounded()
        window.setFrame(NSRect(x: left ? v.minX : v.maxX - w, y: v.minY, width: w, height: v.height), display: true, animate: false)
    }

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let mi = NSMenuItem()
            mi.submenu = m
            main.addItem(mi)
        }
        func it(_ t: String, _ a: Selector, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods
            return i
        }
        let B = BoardView.self
        sub("RefBoard", [
            it("Hide RefBoard", #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            it("Quit RefBoard", #selector(NSApplication.terminate(_:)), "q"),
        ])
        sub("File", [
            it("New Board", #selector(B.newBoard(_:)), "n"),
            it("Open…", #selector(B.openBoard(_:)), "o"),
            .separator(),
            it("Save", #selector(B.saveBoard(_:)), "s"),
            it("Save As…", #selector(B.saveBoardAs(_:)), "s", [.command, .shift]),
            .separator(),
            it("Export PDF for Claude…", #selector(B.exportPDF(_:)), "e"),
        ])
        sub("Edit", [
            it("Undo", #selector(B.undo(_:)), "z"),
            it("Redo", #selector(B.redo(_:)), "z", [.command, .shift]),
            .separator(),
            it("Copy Image", #selector(B.copy(_:)), "c"),
            it("Paste", #selector(B.paste(_:)), "v"),
            it("Duplicate", #selector(B.duplicate(_:)), "d"),
            it("Delete", #selector(B.deleteSelection(_:)), "\u{8}", []),
            it("Select All", #selector(B.selectAll(_:)), "a"),
        ])
        sub("Image", [
            it("Flip Horizontal", #selector(B.flip(_:)), "h", []),
            it("Grayscale", #selector(B.toggleGray(_:)), "g", []),
            it("Arrange", #selector(B.arrange(_:)), "a", []),
        ])
        sub("View", [
            it("Fit All / Selection", #selector(B.fitAll(_:)), "f", []),
            it("Actual Size (100%)", #selector(B.actualSize(_:)), "1", []),
            .separator(),
            it("Always on Top", #selector(B.toggleOnTop(_:)), "t", []),
            it("More Opaque", #selector(B.opacityUp(_:)), "]"),
            it("More Transparent", #selector(B.opacityDown(_:)), "["),
        ])
        sub("Window", [
            it("Snap Left Half", #selector(snapLeft(_:)), "l", []),
            it("Snap Right Half", #selector(snapRight(_:)), "r", []),
            it("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        return main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
