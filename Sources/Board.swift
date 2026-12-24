import AppKit
import QuartzCore
import UniformTypeIdentifiers

final class BoardView: NSView, NSMenuItemValidation {
    private let root = CALayer()
    private let world = CALayer()
    private let outline = CAShapeLayer()
    private let handles = CAShapeLayer()
    private let marquee = CAShapeLayer()
    private let hint = CATextLayer()
    private let toastLayer = CATextLayer()
    private var toastWork: DispatchWorkItem?

    private(set) var items: [Item] = []
    private var selection = Set<Item>()
    private var zoom: CGFloat = 1
    private var pan = CGPoint.zero

    var fileURL: URL?
    var dirty = false {
        didSet {
            window?.isDocumentEdited = dirty
            if dirty { scheduleAutosave() }
        }
    }
    private var autosaveWork: DispatchWorkItem?

    /// Boards that already have a file save themselves ~1s after the last change.
    private func scheduleAutosave() {
        guard fileURL != nil else { return }
        autosaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.dirty, self.fileURL != nil else { return }
            if case .none = self.drag { self.saveBoard(silent: true) } else { self.scheduleAutosave() }
        }
        autosaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private struct Snap { let item: Item; let frame: CGRect; let flipped: Bool; let gray: Bool }
    private var undoStack: [[Snap]] = []
    private var redoStack: [[Snap]] = []
    private var pendingUndo = false

    private enum Drag {
        case none, pan, move
        case resize(Item, anchor: CGPoint, aspect: CGFloat, sx: CGFloat, sy: CGFloat)
        case marquee(start: CGPoint, base: Set<Item>)
    }
    private var drag = Drag.none
    private var last = CGPoint.zero
    private var spaceDown = false
    private var generation = 0
    private let promiseQueue = OperationQueue()

    override init(frame: NSRect) {
        super.init(frame: frame)
        root.backgroundColor = CGColor(gray: 0.11, alpha: 1)
        root.actions = noActions
        layer = root          // layer-hosting: we own the whole layer tree
        wantsLayer = true

        world.anchorPoint = .zero
        world.position = .zero
        world.actions = noActions
        root.addSublayer(world)

        let accent = NSColor.controlAccentColor.cgColor
        for s in [outline, handles, marquee] { s.actions = noActions; root.addSublayer(s) }
        outline.fillColor = nil; outline.strokeColor = accent; outline.lineWidth = 1.5
        handles.fillColor = .white; handles.strokeColor = accent; handles.lineWidth = 1.5
        marquee.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
        marquee.strokeColor = accent; marquee.lineWidth = 1

        hint.string = "Drop images here  ·  ⌘V to paste\nTwo-finger scroll to pan  ·  pinch or ⌘-scroll to zoom"
        hint.font = NSFont.systemFont(ofSize: 14)
        hint.fontSize = 14
        hint.foregroundColor = CGColor(gray: 0.45, alpha: 1)
        hint.alignmentMode = .center
        hint.isWrapped = true
        hint.actions = noActions
        root.addSublayer(hint)

        toastLayer.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        toastLayer.fontSize = 13
        toastLayer.foregroundColor = .white
        toastLayer.backgroundColor = CGColor(gray: 0, alpha: 0.75)
        toastLayer.cornerRadius = 8
        toastLayer.alignmentMode = .center
        toastLayer.opacity = 0
        toastLayer.actions = ["position": NSNull(), "bounds": NSNull(), "string": NSNull(), "contents": NSNull()]
        root.addSublayer(toastLayer)

        promiseQueue.qualityOfService = .userInitiated
        registerForDraggedTypes([.fileURL, .URL, .png, .tiff, .string, NSPasteboard.PasteboardType("public.jpeg")]
            + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        instant {
            hint.frame = CGRect(x: bounds.midX - 260, y: bounds.midY - 22, width: 520, height: 44)
            updateOverlay()
        }
    }

    override func viewDidChangeBackingProperties() {
        let s = window?.backingScaleFactor ?? 2
        for l in [outline, handles, marquee, hint, toastLayer] as [CALayer] { l.contentsScale = s }
    }

    // MARK: Camera

    private func applyCamera() {
        instant {
            world.transform = CATransform3DConcat(CATransform3DMakeScale(zoom, zoom, 1),
                                                  CATransform3DMakeTranslation(pan.x, pan.y, 0))
            updateOverlay()
        }
    }
    private func toWorld(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - pan.x) / zoom, y: (p.y - pan.y) / zoom) }
    private func toScreen(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * zoom + pan.x, y: r.minY * zoom + pan.y, width: r.width * zoom, height: r.height * zoom)
    }
    private func zoomAt(_ p: CGPoint, _ f: CGFloat) {
        let w = toWorld(p)
        zoom = min(max(zoom * f, 0.005), 64)
        pan = CGPoint(x: p.x - w.x * zoom, y: p.y - w.y * zoom)
        applyCamera()
    }
    private func fit(_ list: [Item]) {
        guard let first = list.first else { zoom = 1; pan = .zero; applyCamera(); return }
        let bb = list.dropFirst().reduce(first.frame) { $0.union($1.frame) }
        let m: CGFloat = 40
        zoom = min(max(min((bounds.width - 2 * m) / bb.width, (bounds.height - 2 * m) / bb.height), 0.005), 64)
        pan = CGPoint(x: bounds.midX - bb.midX * zoom, y: bounds.midY - bb.midY * zoom)
        applyCamera()
    }
    private var viewCenter: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    private var mouseOrCenter: CGPoint {
        guard let w = window else { return viewCenter }
        let p = convert(w.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(p) ? p : viewCenter
    }

    // MARK: Overlay

    private func updateOverlay() {
        let path = CGMutablePath(), hp = CGMutablePath()
        for it in selection {
            let r = toScreen(it.frame)
            path.addRect(r)
            for c in [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                      CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)] {
                hp.addRect(CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8))
            }
        }
        outline.path = path
        handles.path = hp
        hint.isHidden = !items.isEmpty
    }

    private func toast(_ s: String) {
        let w = CGFloat(s.count) * 7.6 + 32
        instant {
            toastLayer.string = s
            toastLayer.frame = CGRect(x: bounds.midX - w / 2, y: 24, width: w, height: 26)
            toastLayer.opacity = 1
        }
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.toastLayer.opacity = 0 }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    // MARK: Items

    private func item(at p: CGPoint) -> Item? {
        let w = toWorld(p)
        return items.last { $0.frame.contains(w) }
    }

    private func handle(at p: CGPoint) -> (Item, CGFloat, CGFloat)? {
        for it in selection {
            let r = toScreen(it.frame)
            for (sx, sy) in [(CGFloat(1), CGFloat(1)), (-1, 1), (1, -1), (-1, -1)] {
                let c = CGPoint(x: sx > 0 ? r.maxX : r.minX, y: sy > 0 ? r.maxY : r.minY)
                if abs(p.x - c.x) <= 7, abs(p.y - c.y) <= 7 { return (it, sx, sy) }
            }
        }
        return nil
    }

    private func add(_ new: [Item]) {
        items += new
        instant {
            for it in new { it.sync(); world.addSublayer(it.layer) }
            updateOverlay()
        }
        load(new)
    }

    /// Decode in parallel, nearest-to-viewport first, so what you're looking at appears first.
    private func load(_ list: [Item]) {
        let c = toWorld(viewCenter)
        let todo = list.filter { $0.image == nil && !$0.loading && !$0.failed }
            .sorted { hypot($0.frame.midX - c.x, $0.frame.midY - c.y) < hypot($1.frame.midX - c.x, $1.frame.midY - c.y) }
        for it in todo {
            it.loading = true
            let data = it.blob.data
            Img.queue.addOperation {
                let img = Img.decode(data)
                let gray = (it.gray && img != nil) ? Img.grayscale(img!) : nil
                DispatchQueue.main.async {
                    it.loading = false
                    it.image = img
                    if gray != nil { it.grayImage = gray }
                    it.failed = img == nil
                    instant { it.sync() }
                }
            }
        }
    }

    private func ensureGray(_ it: Item) {
        guard it.gray, it.grayImage == nil, let img = it.image else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let g = Img.grayscale(img)
            DispatchQueue.main.async { it.grayImage = g; instant { it.sync() } }
        }
    }

    private func bringToFront(_ sel: Set<Item>) {
        guard !sel.isEmpty else { return }
        let front = items.filter { sel.contains($0) }
        items = items.filter { !sel.contains($0) } + front
        instant { for it in front { world.addSublayer(it.layer) } }
    }

    private func arrangeItems(_ list: [Item], center c: CGPoint) {
        guard list.count > 1 else { return }
        let hs = list.map { $0.frame.height }.sorted()
        let h = hs[hs.count / 2]
        let ws = list.map { $0.frame.width * h / $0.frame.height }
        let gap = h * 0.04
        let rowW = max(sqrt(ws.reduce(0, +) * h * 1.6), ws.max()!)
        var rows: [[Int]] = [[]]
        var cur: CGFloat = 0
        for (i, w) in ws.enumerated() {
            if cur > 0 && cur + w > rowW { rows.append([]); cur = 0 }
            rows[rows.count - 1].append(i)
            cur += w + gap
        }
        let totalH = CGFloat(rows.count) * h + CGFloat(rows.count - 1) * gap
        var y = c.y + totalH / 2 - h
        for row in rows {
            let rw = row.reduce(0) { $0 + ws[$1] } + gap * CGFloat(row.count - 1)
            var x = c.x - rw / 2
            for i in row {
                list[i].frame = CGRect(x: x, y: y, width: ws[i], height: h)
                x += ws[i] + gap
            }
            y -= h + gap
        }
        instant { list.forEach { $0.sync() }; updateOverlay() }
    }

    // MARK: Undo (cheap snapshots: items are shared references)

    private func snapshot() -> [Snap] { items.map { Snap(item: $0, frame: $0.frame, flipped: $0.flipped, gray: $0.gray) } }
    private func pushUndo() {
        undoStack.append(snapshot())
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
    }
    private func restore(_ s: [Snap]) {
        for x in s { x.item.frame = x.frame; x.item.flipped = x.flipped; x.item.gray = x.gray }
        items = s.map(\.item)
        let live = Set(items)
        selection = selection.filter { live.contains($0) }
        instant {
            world.sublayers = items.map(\.layer)
            items.forEach { $0.sync() }
            updateOverlay()
        }
        items.forEach(ensureGray)
        load(items)
        dirty = true
    }

    // MARK: Mouse

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(e.locationInWindow, from: nil)
        last = p
        let shift = e.modifierFlags.contains(.shift)
        if spaceDown { drag = .pan; NSCursor.closedHand.set(); return }
        if e.clickCount == 2 {
            if let it = item(at: p) { fit([it]) } else { fit(items) }
            drag = .none
            return
        }
        if let (it, sx, sy) = handle(at: p) {
            let r = it.frame
            drag = .resize(it, anchor: CGPoint(x: sx > 0 ? r.minX : r.maxX, y: sy > 0 ? r.minY : r.maxY),
                           aspect: r.width / r.height, sx: sx, sy: sy)
            pendingUndo = true
            return
        }
        if let it = item(at: p) {
            if shift {
                if selection.contains(it) { selection.remove(it); updateOverlay(); drag = .none; return }
                selection.insert(it)
            } else if !selection.contains(it) {
                selection = [it]
            }
            if e.modifierFlags.contains(.option) {   // ⌥-drag duplicates
                pushUndo()
                let copies = items.filter { selection.contains($0) }.map { $0.clone(offset: 0) }
                add(copies)
                selection = Set(copies)
                pendingUndo = false
                dirty = true
            } else {
                pendingUndo = true
            }
            bringToFront(selection)
            drag = .move
        } else {
            if p.y > bounds.height - 28 { window?.performDrag(with: e); return }   // title-bar strip moves window
            if !shift { selection = [] }
            drag = .marquee(start: p, base: selection)
        }
        updateOverlay()
    }

    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        defer { last = p }
        switch drag {
        case .none: break
        case .pan:
            pan.x += p.x - last.x; pan.y += p.y - last.y
            applyCamera()
        case .move:
            if pendingUndo { pushUndo(); pendingUndo = false }
            let dx = (p.x - last.x) / zoom, dy = (p.y - last.y) / zoom
            instant {
                for it in selection { it.frame = it.frame.offsetBy(dx: dx, dy: dy); it.sync() }
                updateOverlay()
            }
            dirty = true
        case let .resize(it, a, aspect, sx, sy):
            if pendingUndo { pushUndo(); pendingUndo = false }
            let w0 = toWorld(p)
            let w = max(abs(w0.x - a.x), abs(w0.y - a.y) * aspect, 8 / zoom)
            let h = w / aspect
            it.frame = CGRect(x: sx > 0 ? a.x : a.x - w, y: sy > 0 ? a.y : a.y - h, width: w, height: h)
            instant { it.sync(); updateOverlay() }
            dirty = true
        case let .marquee(s, base):
            let r = CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
            let wr = CGRect(x: (r.minX - pan.x) / zoom, y: (r.minY - pan.y) / zoom, width: r.width / zoom, height: r.height / zoom)
            selection = base.union(items.filter { $0.frame.intersects(wr) })
            instant { marquee.path = CGPath(rect: r, transform: nil); updateOverlay() }
        }
    }

    override func mouseUp(with e: NSEvent) {
        if case .marquee = drag { instant { marquee.path = nil } }
        drag = .none
        pendingUndo = false
        (spaceDown ? NSCursor.openHand : NSCursor.arrow).set()
    }

    // Right or middle drag = pan
    override func rightMouseDown(with e: NSEvent) { last = convert(e.locationInWindow, from: nil); drag = .pan }
    override func rightMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func rightMouseUp(with e: NSEvent) { mouseUp(with: e) }
    override func otherMouseDown(with e: NSEvent) { rightMouseDown(with: e) }
    override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func otherMouseUp(with e: NSEvent) { mouseUp(with: e) }

    override func scrollWheel(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if e.hasPreciseScrollingDeltas && !e.modifierFlags.contains(.command) {
            pan.x += e.scrollingDeltaX
            pan.y -= e.scrollingDeltaY
            applyCamera()
        } else {
            zoomAt(p, exp(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.006 : 0.1)))
        }
    }

    override func magnify(with e: NSEvent) { zoomAt(convert(e.locationInWindow, from: nil), 1 + e.magnification) }
    override func smartMagnify(with e: NSEvent) {
        if let it = item(at: convert(e.locationInWindow, from: nil)) { fit([it]) } else { fit(items) }
    }

    // MARK: Keyboard

    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 49: if !spaceDown { spaceDown = true; NSCursor.openHand.set() }   // space
        case 51, 117: deleteSelection(nil)
        case 53: selection = []; updateOverlay()                                // esc
        case 123: nudge(-1, 0, e)
        case 124: nudge(1, 0, e)
        case 125: nudge(0, -1, e)
        case 126: nudge(0, 1, e)
        default:
            if NSApp.mainMenu?.performKeyEquivalent(with: e) != true { super.keyDown(with: e) }
        }
    }

    override func keyUp(with e: NSEvent) {
        if e.keyCode == 49 { spaceDown = false; NSCursor.arrow.set() }
    }

    private func nudge(_ x: CGFloat, _ y: CGFloat, _ e: NSEvent) {
        guard !selection.isEmpty else { return }
        if !e.isARepeat { pushUndo() }
        let k = (e.modifierFlags.contains(.shift) ? 10 : 1) / zoom
        instant {
            for it in selection { it.frame = it.frame.offsetBy(dx: x * k, dy: y * k); it.sync() }
            updateOverlay()
        }
        dirty = true
    }

    // MARK: Ingest (drop / paste / files / web)

    private func ingest(at p: CGPoint, _ produce: @escaping () -> [(Data, String?)]) {
        let gen = generation
        DispatchQueue.global(qos: .userInitiated).async {
            let pairs: [(Data, CGSize, String?)] = produce().compactMap { d, src in Img.normalize(d).flatMap { n in Img.size(n).map { (n, $0, src) } } }
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.generation else { return }
                if pairs.isEmpty { self.toast("No images found"); return }
                self.place(pairs, at: p)
            }
        }
    }

    private func place(_ pairs: [(Data, CGSize, String?)], at sp: CGPoint) {
        pushUndo()
        let c = toWorld(sp)
        let maxW = bounds.width * 0.8 / zoom, maxH = bounds.height * 0.8 / zoom
        let gap = 10 / zoom
        let sizes = pairs.map { (_, s, _) -> CGSize in
            let k = min(1, maxW / s.width, maxH / s.height)
            return CGSize(width: s.width * k, height: s.height * k)
        }
        var x = c.x - (sizes.reduce(0) { $0 + $1.width } + gap * CGFloat(sizes.count - 1)) / 2
        var new: [Item] = []
        for (i, (d, _, src)) in pairs.enumerated() {
            let s = sizes[i]
            new.append(Item(blob: Blob(d, source: src), frame: CGRect(x: x, y: c.y - s.height / 2, width: s.width, height: s.height)))
            x += s.width + gap
        }
        if new.count > 3 { arrangeItems(new, center: c) }
        selection = Set(new)
        add(new)
        dirty = true
        if new.count > 1 { toast("Added \(new.count) images") }
    }

    func loadFiles(_ urls: [URL], at p: CGPoint? = nil) {
        let p = p ?? mouseOrCenter
        if let b = urls.first(where: { $0.pathExtension.lowercased() == "refb" }) {
            if confirmDiscard() { openFile(b) }
            return
        }
        // .webloc / .url shortcuts (e.g. a link dragged out of a browser) → fetch the link
        let links = urls.compactMap(Self.shortcutTarget)
        if !links.isEmpty { fetchFirst(links, at: p, otherwise: { [weak self] in self?.toast("Couldn't get an image from that link") }) }
        let rest = urls.filter { Self.shortcutTarget($0) == nil }
        guard !rest.isEmpty else { return }
        ingest(at: p) {
            var files: [URL] = []
            for u in rest {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                    let kids = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil,
                                                                             options: [.skipsHiddenFiles])) ?? []
                    files += kids.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                } else {
                    files.append(u)
                }
            }
            return files.compactMap { u in (try? Data(contentsOf: u, options: .mappedIfSafe)).map { ($0, u.lastPathComponent) } }
        }
    }

    private static func shortcutTarget(_ f: URL) -> URL? {
        switch f.pathExtension.lowercased() {
        case "webloc":
            guard let d = try? Data(contentsOf: f),
                  let pl = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
                  let s = pl["URL"] as? String else { return nil }
            return URL(string: s)
        case "url":
            guard let s = try? String(contentsOf: f, encoding: .utf8),
                  let line = s.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("URL=") }) else { return nil }
            return URL(string: String(line.dropFirst(4)))
        default: return nil
        }
    }

    // MARK: Web fetching

    private static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    static func fetch(_ u: URL, referer: URL? = nil, _ done: @escaping (Data?, String?) -> Void) {
        var req = URLRequest(url: u, timeoutInterval: 20)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("image/avif,image/webp,image/apng,image/*,text/html;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if let r = referer ?? u.host.map({ URL(string: "\(u.scheme ?? "https")://\($0)/")! }) {
            req.setValue(r.absoluteString, forHTTPHeaderField: "Referer")
        }
        URLSession.shared.dataTask(with: req) { d, r, _ in
            let http = r as? HTTPURLResponse
            let ok = http.map { (200..<300).contains($0.statusCode) } ?? true
            done(ok ? d : nil, http?.value(forHTTPHeaderField: "Content-Type"))
        }.resume()
    }

    private static func isHTML(_ d: Data, _ type: String?) -> Bool {
        if type?.lowercased().contains("html") == true { return true }
        guard let s = String(data: d.prefix(1024), encoding: .utf8)?.lowercased() else { return false }
        return s.contains("<!doctype html") || s.contains("<html") || s.contains("<head")
    }

    private static func firstMatch(_ pat: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    /// Decodes the HTML entities and JSON escapes that sites use inside URLs.
    private static func unescape(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "\\u002F", with: "/").replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "")
        guard out.contains("&#"), let re = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") else { return out }
        for m in re.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
            guard let r = Range(m.range, in: out), let hr = Range(m.range(at: 1), in: out), let nr = Range(m.range(at: 2), in: out),
                  let n = UInt32(out[nr], radix: out[hr].isEmpty ? 10 : 16), let c = UnicodeScalar(n) else { continue }
            out.replaceSubrange(r, with: String(Character(c)))
        }
        return out
    }

    /// The page's main image: og:image / twitter:image / image_src.
    static func metaImages(_ s: String, base: URL?) -> [URL] {
        var out: [URL] = []
        for key in ["og:image:secure_url", "og:image:url", "og:image", "twitter:image:src", "twitter:image"] {
            let k = NSRegularExpression.escapedPattern(for: key)
            for pat in ["<meta[^>]*?(?:property|name|itemprop)=[\"']\(k)[\"'][^>]*?content=[\"']([^\"']+)[\"']",
                        "<meta[^>]*?content=[\"']([^\"']+)[\"'][^>]*?(?:property|name|itemprop)=[\"']\(k)[\"']"] {
                if let v = firstMatch(pat, in: s), let u = URL(string: unescape(v), relativeTo: base)?.absoluteURL { out.append(u) }
            }
        }
        if let v = firstMatch("<link[^>]*?rel=[\"']image_src[\"'][^>]*?href=[\"']([^\"']+)[\"']", in: s),
           let u = URL(string: unescape(v), relativeTo: base)?.absoluteURL { out.append(u) }
        return out
    }

    /// <img> sources, picking the largest srcset candidate first.
    static func imgSources(_ s: String, base: URL?) -> [URL] {
        guard let re = try? NSRegularExpression(pattern: "<img\\b[^>]*>", options: .caseInsensitive) else { return [] }
        var out: [URL] = []
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).prefix(40) {
            guard let r = Range(m.range, in: s) else { continue }
            let tag = String(s[r])
            for attr in ["srcset", "data-srcset"] {
                if let set = firstMatch("\\s\(attr)=[\"']([^\"']+)[\"']", in: tag) {
                    let best = set.split(separator: ",").compactMap { part -> (String, Double)? in
                        let bits = part.trimmingCharacters(in: .whitespaces).split(separator: " ")
                        guard let url = bits.first else { return nil }
                        let w = bits.count > 1 ? Double(bits[1].dropLast()) ?? 1 : 1
                        return (String(url), w)
                    }.max { $0.1 < $1.1 }
                    if let b = best, let u = URL(string: unescape(b.0), relativeTo: base)?.absoluteURL { out.append(u) }
                }
            }
            for attr in ["data-src", "data-original", "src"] {
                if let v = firstMatch("\\s\(attr)=[\"']([^\"']+)[\"']", in: tag),
                   let u = URL(string: unescape(v), relativeTo: base)?.absoluteURL { out.append(u) }
            }
        }
        return out
    }

    /// Higher-resolution versions of known CDN images.
    static func upgrades(_ u: URL) -> [URL] {
        let s = u.absoluteString
        var out: [URL] = []
        let host = u.host?.lowercased() ?? ""
        if host.hasSuffix("pinimg.com") {
            let o = s.replacingOccurrences(of: "/[0-9]+x[0-9]*/", with: "/originals/", options: .regularExpression)
            if o != s, let x = URL(string: o) { out.append(x) }
        }
        if host == "pbs.twimg.com", var c = URLComponents(url: u, resolvingAgainstBaseURL: false) {
            c.queryItems = (c.queryItems ?? []).filter { $0.name != "name" } + [URLQueryItem(name: "name", value: "orig")]
            if let x = c.url, x != u { out.append(x) }
        }
        return out
    }

    /// Redirect wrappers (Google Images, Bing, Facebook, etc.) carry the real URL in a query parameter.
    static func unwrap(_ u: URL) -> [URL] {
        guard let items = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems else { return [] }
        return ["imgurl", "mediaurl", "image_url", "img_url", "imgrefurl", "u", "url"].compactMap { k in
            items.first(where: { $0.name == k })?.value.flatMap(URL.init(string:))
        }.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    /// Resolves any URL (image, page, wrapper) to decodable image data.
    static func resolveImage(_ u: URL, depth: Int = 0, _ done: @escaping (Data?) -> Void) {
        let candidates = unwrap(u) + upgrades(u) + [u]
        func next(_ list: ArraySlice<URL>) {
            guard let c = list.first else { done(nil); return }
            fetch(c) { d, type in
                guard let d else { next(list.dropFirst()); return }
                if let img = Img.normalize(d), Img.size(img) != nil { done(img); return }
                if depth < 1, isHTML(d, type),
                   let html = String(data: d.prefix(4_000_000), encoding: .utf8) ?? String(data: d.prefix(4_000_000), encoding: .isoLatin1) {
                    let found = metaImages(html, base: c) + imgSources(html, base: c).prefix(3)
                    func tryPage(_ q: ArraySlice<URL>) {
                        guard let f = q.first else { next(list.dropFirst()); return }
                        resolveImage(f, depth: depth + 1) { img in if let img { done(img) } else { tryPage(q.dropFirst()) } }
                    }
                    tryPage(ArraySlice(found))
                    return
                }
                next(list.dropFirst())
            }
        }
        if u.scheme?.lowercased() == "data" {
            fetch(u) { d, _ in done(d.flatMap(Img.normalize)) }
            return
        }
        next(ArraySlice(candidates))
    }

    /// Tries each URL in order; the first one that yields an image wins.
    private func fetchFirst(_ urls: [URL], at p: CGPoint, otherwise: @escaping () -> Void) {
        var seen = Set<String>()
        let list = urls.filter { seen.insert($0.absoluteString).inserted }
        guard !list.isEmpty else { otherwise(); return }
        toast("Downloading…")
        func go(_ q: ArraySlice<URL>) {
            guard let u = q.first else { DispatchQueue.main.async(execute: otherwise); return }
            Self.resolveImage(u) { d in
                if let d {
                    let src = u.scheme?.lowercased() == "data" ? nil : u.absoluteString
                    DispatchQueue.main.async { [weak self] in self?.ingest(at: p) { [(d, src)] } }
                } else { go(q.dropFirst()) }
            }
        }
        go(ArraySlice(list))
    }

    // MARK: Pasteboard (paste + drag/drop)

    private static let imageTypes = ["public.png", "public.jpeg", "org.webmproject.webp", "public.heic", "public.avif",
                                     "com.compuserve.gif", "public.svg-image", "com.microsoft.bmp"]
        .map { NSPasteboard.PasteboardType($0) }

    @discardableResult
    private func readPasteboard(_ pb: NSPasteboard, at p: CGPoint) -> Bool {
        // 1. Real files (Finder, Desktop)
        if let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            loadFiles(files, at: p); return true
        }

        // Read everything now — a drag pasteboard is only valid during the drop.
        var raw: Data? = nil
        for t in Self.imageTypes { if let d = pb.data(forType: t), !d.isEmpty { raw = d; break } }
        let tiff = raw == nil ? pb.data(forType: .tiff) : nil

        var urls: [URL] = []
        let pageURL = (pb.readObjects(forClasses: [NSURL.self]) as? [URL])?.first
        if let html = pb.string(forType: .html) {
            urls += Self.imgSources(html, base: pageURL) + Self.metaImages(html, base: pageURL)
        }
        if let objs = pb.readObjects(forClasses: [NSURL.self]) as? [URL] { urls += objs }
        if let s = pb.string(forType: .string) {
            urls += s.split(whereSeparator: \.isWhitespace).compactMap { URL(string: String($0)) }
        }
        urls = urls.filter { ["http", "https", "data"].contains($0.scheme?.lowercased() ?? "") }
        let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []

        let failed: () -> Void = { [weak self] in self?.toast("Couldn't get an image from that") }

        // 2. Image bytes on the pasteboard — instant and works for logged-in sites.
        //    Exception: a known CDN with a full-res original available (Pinterest, X) → fetch that first.
        let local: (() -> Void)? = raw.map { d in { [weak self] in self?.ingest(at: p) { [(d, "pasted from clipboard")] } } }
            ?? tiff.map { d in { [weak self] in self?.ingest(at: p) { [(Img.reencodePNG(d) ?? d, "pasted from clipboard")] } } }
        if let local {
            let better = urls.filter { !Self.upgrades($0).isEmpty }
            if better.isEmpty { local() } else { fetchFirst(better, at: p, otherwise: local) }
            return true
        }

        // 3. Browser file promises (Chrome/Safari/Photos drags). If the promised file isn't an image
        //    (e.g. a .webloc for a link), fall back to the URLs.
        if !promises.isEmpty {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("RefBoard-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var fellBack = false
            for pr in promises {
                pr.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: promiseQueue) { file, err in
                    let d = err == nil ? (try? Data(contentsOf: file)) : nil
                    let isImage = d.flatMap(Img.normalize).flatMap(Img.size) != nil
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if isImage { self.loadFiles([file], at: p); return }
                        if let link = Self.shortcutTarget(file) { self.fetchFirst([link], at: p, otherwise: failed); return }
                        if !fellBack { fellBack = true; self.fetchFirst(urls, at: p, otherwise: failed) }
                    }
                }
            }
            return true
        }

        // 4. Links: image URLs, page URLs (og:image), redirect wrappers.
        if !urls.isEmpty { fetchFirst(urls, at: p, otherwise: failed); return true }
        return false
    }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        return readPasteboard(s.draggingPasteboard, at: convert(s.draggingLocation, from: nil))
    }

    // MARK: Menu actions

    @objc func paste(_ sender: Any?) {
        if !readPasteboard(.general, at: mouseOrCenter) { toast("Nothing to paste") }
    }

    @objc func copy(_ sender: Any?) {
        guard let it = items.last(where: { selection.contains($0) }), let img = it.image else { return }
        let pi = NSPasteboardItem()
        if let png = Img.png(img) { pi.setData(png, forType: .png) }
        if let tiff = NSImage(cgImage: img, size: .zero).tiffRepresentation { pi.setData(tiff, forType: .tiff) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([pi])
        toast("Copied image")
    }

    @objc func duplicate(_ sender: Any?) {
        guard !selection.isEmpty else { return }
        pushUndo()
        let copies = items.filter { selection.contains($0) }.map { $0.clone(offset: 20 / zoom) }
        selection = Set(copies)
        add(copies)
        dirty = true
    }

    @objc func deleteSelection(_ sender: Any?) {
        guard !selection.isEmpty else { return }
        pushUndo()
        instant { for it in selection { it.layer.removeFromSuperlayer() } }
        items.removeAll { selection.contains($0) }
        selection = []
        updateOverlay()
        dirty = true
    }

    override func selectAll(_ sender: Any?) { selection = Set(items); updateOverlay() }

    @objc func undo(_ sender: Any?) {
        guard let s = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(snapshot()); restore(s)
    }
    @objc func redo(_ sender: Any?) {
        guard let s = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(snapshot()); restore(s)
    }

    @objc func fitAll(_ sender: Any?) { fit(selection.isEmpty ? items : items.filter { selection.contains($0) }) }
    @objc func actualSize(_ sender: Any?) { zoomAt(viewCenter, 1 / zoom); toast("100%") }

    @objc func flip(_ sender: Any?) {
        guard !selection.isEmpty else { return }
        pushUndo()
        instant { for it in selection { it.flipped.toggle(); it.sync() } }
        dirty = true
    }

    @objc func toggleGray(_ sender: Any?) {
        guard !selection.isEmpty else { return }
        pushUndo()
        instant { for it in selection { it.gray.toggle(); it.sync() } }
        selection.forEach(ensureGray)
        dirty = true
    }

    @objc func arrange(_ sender: Any?) {
        let list = selection.isEmpty ? items : items.filter { selection.contains($0) }
        guard list.count > 1 else { return }
        pushUndo()
        let bb = list.dropFirst().reduce(list[0].frame) { $0.union($1.frame) }
        arrangeItems(list, center: CGPoint(x: bb.midX, y: bb.midY))
        dirty = true
    }

    @objc func toggleOnTop(_ sender: Any?) {
        guard let w = window else { return }
        let on = w.level != .floating
        w.level = on ? .floating : .normal
        w.collectionBehavior = on ? [.canJoinAllSpaces, .fullScreenAuxiliary] : []
        toast(on ? "Always on top: ON" : "Always on top: OFF")
    }

    @objc func opacityUp(_ sender: Any?) { setOpacity(+0.1) }
    @objc func opacityDown(_ sender: Any?) { setOpacity(-0.1) }
    private func setOpacity(_ d: CGFloat) {
        guard let w = window else { return }
        w.alphaValue = min(1, max(0.15, w.alphaValue + d))
        toast("Opacity \(Int((w.alphaValue * 100).rounded()))%")
    }

    func validateMenuItem(_ m: NSMenuItem) -> Bool {
        if m.action == #selector(toggleOnTop(_:)) { m.state = window?.level == .floating ? .on : .off }
        return true
    }

    // MARK: Files

    func clear() {
        generation += 1
        Img.queue.cancelAllOperations()
        instant { world.sublayers = nil }
        items = []; selection = []; undoStack = []; redoStack = []
        zoom = 1; pan = .zero
        applyCamera()
        fileURL = nil
        dirty = false
        updateTitle()
    }

    @objc func newBoard(_ sender: Any?) { if confirmDiscard() { clear() } }

    @objc func openBoard(_ sender: Any?) {
        guard confirmDiscard() else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [boardType]
        if p.runModal() == .OK, let u = p.url { openFile(u) }
    }

    func openFile(_ url: URL) {
        do {
            let f = try BoardFile.read(url)
            clear()
            zoom = f.zoom; pan = f.pan
            applyCamera()
            add(f.items)
            items.forEach(ensureGray)
            fileURL = url
            dirty = false
            updateTitle()
            if items.contains(where: { toScreen($0.frame).intersects(bounds) }) == false { fit(items) }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @discardableResult @objc func saveBoard(_ sender: Any?) -> Bool { saveBoard(silent: false) }

    @discardableResult func saveBoard(silent: Bool) -> Bool {
        guard let u = fileURL else { return saveBoardAs(nil) }
        autosaveWork?.cancel()
        do {
            let t = CFAbsoluteTimeGetCurrent()
            try BoardFile(zoom: zoom, pan: pan, items: items).write(to: u)
            dirty = false
            if !silent { toast(String(format: "Saved in %.0f ms", (CFAbsoluteTimeGetCurrent() - t) * 1000)) }
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    @discardableResult @objc func saveBoardAs(_ sender: Any?) -> Bool {
        let p = NSSavePanel()
        p.allowedContentTypes = [boardType]
        p.nameFieldStringValue = fileURL?.lastPathComponent ?? "Board.refb"
        guard p.runModal() == .OK, let u = p.url else { return false }
        fileURL = u
        updateTitle()
        return saveBoard(sender)
    }

    @objc func exportPDF(_ sender: Any?) {
        guard !items.isEmpty else { toast("Nothing to export"); return }
        let name = fileURL?.deletingPathExtension().lastPathComponent ?? "Board"
        let p = NSSavePanel()
        p.allowedContentTypes = [.pdf]
        p.nameFieldStringValue = name + ".pdf"
        guard p.runModal() == .OK, let u = p.url else { return }
        do {
            try BoardFile(zoom: zoom, pan: pan, items: items).exportPDF(to: u, name: name)
            toast("Exported PDF")
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    func confirmDiscard() -> Bool {
        guard dirty else { return true }
        if fileURL != nil { return saveBoard(silent: true) }   // existing file: just save, no prompt
        guard !items.isEmpty else { return true }
        let a = NSAlert()
        a.messageText = "Save this board before closing?"
        a.informativeText = "It hasn't been saved yet. Your images will be lost if you don't save."
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Don't Save")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: return saveBoard(nil)
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    private func updateTitle() {
        window?.title = fileURL?.deletingPathExtension().lastPathComponent ?? "RefBoard"
        window?.representedURL = fileURL
    }
}
