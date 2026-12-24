import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - .refb package format (v2)
// A .refb is a folder package (one file in Finder) laid out so people and AI assistants can read it as is:
//   README.md     what the board is, plus a table of every image: position, size, layer, edits, source
//   board.json    exact board state; items listed bottom layer first, coordinates top-left origin, y down
//   overview.jpg  the whole board rendered with numbered labels that match README.md and board.json
//   images/       original image bytes, deduplicated, named by label order and source
// File > Export PDF for Claude writes the same content as one PDF, for claude.ai (which can't open folders).
// v1 boards (one binary file) still open; they're converted to a package on the next save.

enum BoardError: Error { case corrupt, notBoard }

let boardType = UTType("local.refboard.board") ?? UTType(filenameExtension: "refb", conformingTo: .package) ?? .package

private struct BoardJSON: Codable {
    var format = "refboard-board"
    var version = 2
    var about = "RefBoard reference board. See README.md for a readable summary. left/top are canvas coordinates with y "
        + "increasing down (README positions are relative to the board's top-left). items are listed bottom layer first; "
        + "label is the number drawn on overview.jpg. Image files are unmodified originals; flipped/grayscale are display edits."
    var camera: Camera
    var images: [Image]
    var items: [Entry]

    struct Camera: Codable { var zoom: Double; var panX: Double; var panY: Double }
    struct Image: Codable { var id: Int; var file: String; var source: String?; var pixelWidth: Int?; var pixelHeight: Int? }
    struct Entry: Codable {
        var label: Int; var image: Int
        var left: Double; var top: Double; var width: Double; var height: Double
        var flipped: Bool; var grayscale: Bool
    }
}

/// Reading-order numbering and plain-language positions, shared by README, overview and PDF.
struct BoardLayout {
    let items: [Item]
    let bounds: CGRect          // world space, y-up
    let order: [Int]            // item indices in reading order (rows top to bottom, then left to right)
    let label: [Int]            // 1-based label for each item index

    init(_ items: [Item]) {
        self.items = items
        bounds = items.dropFirst().reduce(items.first?.frame ?? .zero) { $0.union($1.frame) }
        var rows: [[Int]] = []
        for i in items.indices.sorted(by: { items[$0].frame.maxY > items[$1].frame.maxY }) {
            let f = items[i].frame
            if let first = rows.last?.first,
               items[first].frame.maxY - f.maxY < min(items[first].frame.height, f.height) * 0.5 {
                rows[rows.count - 1].append(i)
            } else {
                rows.append([i])
            }
        }
        order = rows.flatMap { $0.sorted { items[$0].frame.minX < items[$1].frame.minX } }
        var l = Array(repeating: 0, count: items.count)
        for (n, i) in order.enumerated() { l[i] = n + 1 }
        label = l
    }

    /// Top-left corner relative to the board's top-left, y down.
    func position(_ f: CGRect) -> CGPoint { CGPoint(x: f.minX - bounds.minX, y: bounds.maxY - f.maxY) }

    func region(_ f: CGRect) -> String {
        let fx = bounds.width > 0 ? (f.midX - bounds.minX) / bounds.width : 0.5
        let fy = bounds.height > 0 ? (bounds.maxY - f.midY) / bounds.height : 0.5
        let v = fy < 1 / 3.0 ? "top" : fy < 2 / 3.0 ? "middle" : "bottom"
        let h = fx < 1 / 3.0 ? "left" : fx < 2 / 3.0 ? "center" : "right"
        switch (v, h) {
        case ("middle", "center"): return "center"
        case ("middle", _): return h
        case (_, "center"): return v
        default: return "\(v)-\(h)"
        }
    }
}

struct BoardFile {
    var zoom: CGFloat
    var pan: CGPoint
    var items: [Item]

    // MARK: Write

    /// Unique images, numbered in the order they first appear when reading the board.
    private func catalog(_ layout: BoardLayout) -> (blobs: [Blob], blobID: [ObjectIdentifier: Int], images: [BoardJSON.Image]) {
        var blobID: [ObjectIdentifier: Int] = [:]
        var blobs: [Blob] = []
        for i in layout.order where blobID[ObjectIdentifier(items[i].blob)] == nil {
            blobID[ObjectIdentifier(items[i].blob)] = blobs.count + 1
            blobs.append(items[i].blob)
        }
        let images = blobs.enumerated().map { n, b -> BoardJSON.Image in
            let px = Img.size(b.data)
            return .init(id: n + 1, file: "images/" + String(format: "%03d", n + 1) + Self.slug(b.source) + "." + b.fileExtension,
                         source: b.source, pixelWidth: px.map { Int($0.width) }, pixelHeight: px.map { Int($0.height) })
        }
        return (blobs, blobID, images)
    }

    /// Writes the package, swapping it into place only once complete.
    func write(to url: URL) throws {
        let fm = FileManager.default
        let name = url.deletingPathExtension().lastPathComponent
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try fm.createDirectory(at: tmp.appendingPathComponent("images"), withIntermediateDirectories: true)
        var done = false
        defer { if !done { try? fm.removeItem(at: tmp) } }

        let layout = BoardLayout(items)
        Self.preparePreviews(items)

        let (blobs, blobID, images) = catalog(layout)
        var written: [(Blob, String, UInt64?)] = []
        for (b, img) in zip(blobs, images) {
            let rel = img.file
            let dst = tmp.appendingPathComponent(rel)
            // Clone the previous save's file when it's still the same bytes (APFS: instant, no extra space).
            if !(b.validFile.map { (try? fm.copyItem(at: $0, to: dst)) != nil } ?? false) { try b.data.write(to: dst) }
            written.append((b, rel, Self.inode(dst)))
        }

        let json = BoardJSON(
            camera: .init(zoom: Double(zoom), panX: Double(pan.x), panY: Double(pan.y)),
            images: images,
            items: items.enumerated().map { i, it in
                .init(label: layout.label[i], image: blobID[ObjectIdentifier(it.blob)]!,
                      left: it.frame.minX, top: -it.frame.maxY, width: it.frame.width, height: it.frame.height,
                      flipped: it.flipped, grayscale: it.gray)
            })
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(json).write(to: tmp.appendingPathComponent("board.json"))

        let overview = Self.renderOverview(layout).flatMap { Img.jpeg($0, quality: 0.85) }
        if let overview { try overview.write(to: tmp.appendingPathComponent("overview.jpg")) }

        try Data(Self.readme(name: name, layout: layout, images: images, blobID: blobID).utf8)
            .write(to: tmp.appendingPathComponent("README.md"))

        // Swap into place. Blobs memory-mapped from the old file stay valid after it's unlinked.
        if fm.fileExists(atPath: url.path) {
            let old = tmp.appendingPathExtension("old")
            guard rename(url.path, old.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            guard rename(tmp.path, url.path) == 0 else { _ = rename(old.path, url.path); throw CocoaError(.fileWriteUnknown) }
            try? fm.removeItem(at: old)
        } else {
            guard rename(tmp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        done = true
        for (b, rel, ino) in written { b.file = ino.map { (url.appendingPathComponent(rel), $0) } }
    }

    /// One PDF with the same content as the package: overview page, then a captioned page per image.
    func exportPDF(to url: URL, name: String) throws {
        let layout = BoardLayout(items)
        Self.preparePreviews(items)
        let (_, blobID, images) = catalog(layout)
        let overview = Self.renderOverview(layout).flatMap { Img.jpeg($0, quality: 0.85) }
        try writeAIPDF(to: url, name: name, layout: layout, images: images, blobID: blobID, overview: overview)
    }

    private static func preparePreviews(_ items: [Item]) {
        var need: [ObjectIdentifier: (Blob, Bool)] = [:]
        for it in items {
            let k = ObjectIdentifier(it.blob)
            need[k] = (it.blob, (need[k]?.1 ?? false) || it.gray)
        }
        let list = need.values.filter { $0.0.preview == nil || ($0.1 && $0.0.grayPreview == nil) }
        DispatchQueue.concurrentPerform(iterations: list.count) { list[$0].0.ensurePreviews(gray: list[$0].1) }
    }

    private static func slug(_ source: String?) -> String {
        guard let s = source else { return "" }
        let last = (URL(string: s)?.lastPathComponent).flatMap { $0.isEmpty || $0 == "/" ? nil : $0 } ?? s
        let base = (last as NSString).deletingPathExtension.lowercased()
        let cleaned = base.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        return cleaned.isEmpty ? "" : "-" + String(cleaned.prefix(40))
    }

    static func inode(_ u: URL) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: u.path)[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    // MARK: Overview render

    private static func renderOverview(_ layout: BoardLayout, maxSide: CGFloat = 2048) -> CGImage? {
        guard !layout.items.isEmpty else { return nil }
        let b = layout.bounds
        let pad = max(b.width, b.height) * 0.02
        let area = b.insetBy(dx: -pad, dy: -pad)
        let k = min(maxSide / max(area.width, area.height), 4)
        let W = max(1, Int(ceil(area.width * k))), H = max(1, Int(ceil(area.height * k)))
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.11, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.interpolationQuality = .high
        ctx.saveGState()
        ctx.scaleBy(x: k, y: k)
        ctx.translateBy(x: -area.minX, y: -area.minY)   // world is y-up like CoreGraphics
        for it in layout.items { drawItem(it, in: it.frame, ctx) }
        ctx.restoreGState()

        // Labels last so even covered images can be referred to by number.
        let fontSize = max(14, maxSide / 80)
        for (i, it) in layout.items.enumerated() {
            let corner = CGPoint(x: (it.frame.minX - area.minX) * k, y: (it.frame.maxY - area.minY) * k)
            badge("\(layout.label[i])", at: corner, size: fontSize, ctx)
        }
        return ctx.makeImage()
    }

    /// Draws an item as it appears on the board (flip + grayscale), into `rect` in the context's current space.
    private static func drawItem(_ it: Item, in rect: CGRect, _ ctx: CGContext, pdf: [ObjectIdentifier: CGImage]? = nil) {
        let img: CGImage? = pdf.map { $0[ObjectIdentifier(it)] } ?? (it.gray ? (it.blob.grayPreview ?? it.blob.preview) : it.blob.preview)
        ctx.saveGState()
        if it.flipped { ctx.translateBy(x: rect.midX * 2, y: 0); ctx.scaleBy(x: -1, y: 1) }
        if let img {
            ctx.draw(img, in: rect)
        } else {
            ctx.setFillColor(CGColor(gray: 0.3, alpha: 1)); ctx.fill(rect)
        }
        ctx.restoreGState()
    }

    private static func badge(_ s: String, at corner: CGPoint, size: CGFloat, _ ctx: CGContext) {
        let str = NSAttributedString(string: s, attributes: [
            .font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: NSColor.white,
        ])
        let t = str.size()
        let r = CGRect(x: corner.x + size * 0.3, y: corner.y - size * 0.3 - t.height - size * 0.3,
                       width: t.width + size * 0.6, height: t.height + size * 0.3)
        ctx.saveGState()
        ctx.setFillColor(CGColor(red: 0.85, green: 0.1, blue: 0.3, alpha: 0.95))
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: size * 0.3, cornerHeight: size * 0.3, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
        withAppKit(ctx) { str.draw(at: CGPoint(x: r.minX + size * 0.3, y: r.minY + size * 0.15)) }
    }

    private static func withAppKit(_ ctx: CGContext, _ f: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        f()
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: Text descriptions

    private static func edits(_ it: Item) -> String {
        let e = [it.flipped ? "flipped horizontally" : nil, it.gray ? "grayscale" : nil].compactMap { $0 }
        return e.isEmpty ? "none" : e.joined(separator: ", ")
    }

    private static func px(_ v: CGFloat) -> String { String(Int(v.rounded())) }

    private static func readme(name: String, layout: BoardLayout, images: [BoardJSON.Image],
                               blobID: [ObjectIdentifier: Int]) -> String {
        let items = layout.items
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        var s = """
        # RefBoard board: \(name)

        This folder is a **RefBoard reference board**: a mood/reference board of images arranged freely on a canvas, \
        the way an artist or designer collects visual references. It is written to be read by people and AI assistants.

        **How to read it**
        1. Look at `overview.jpg` first. It shows the whole board as laid out; each image has a numbered pink label.
        2. The table below lists every image by that number, in reading order (top to bottom, left to right).
        3. Full-resolution originals are in `images/`. They are unmodified; "flipped" and "grayscale" are only how \
        the image is shown on the board.
        4. `board.json` is the exact app state, for tools. Edit it only if you keep its structure.

        - Images on board: \(items.count) (\(images.count) unique files)
        - Board size: \(px(layout.bounds.width)) × \(px(layout.bounds.height)) px
        - Saved: \(f.string(from: Date()))

        """
        guard !items.isEmpty else { return s + "\nThe board is empty.\n" }
        s += """

        ## Images

        Position is the image's top-left corner measured from the board's top-left, in board pixels. \
        Size is how large it is displayed on the board, so larger images were given more space by the user. \
        Layer 1 is the bottom; higher layers sit on top where images overlap.

        | # | Region | Position (x, y) | Size on board | Layer | Edits | File | Original px | Source |
        |---|---|---|---|---|---|---|---|---|

        """
        for i in layout.order {
            let it = items[i]
            let img = images[blobID[ObjectIdentifier(it.blob)]! - 1]
            let p = layout.position(it.frame)
            let orig = img.pixelWidth.map { "\($0) × \(img.pixelHeight ?? 0)" } ?? "?"
            let src = (img.source ?? "unknown").replacingOccurrences(of: "|", with: "%7C")
            s += "| \(layout.label[i]) | \(layout.region(it.frame)) | \(px(p.x)), \(px(p.y)) | "
                + "\(px(it.frame.width)) × \(px(it.frame.height)) | \(i + 1) | \(edits(it)) | `\(img.file)` | \(orig) | \(src) |\n"
        }
        let dupes = Dictionary(grouping: items.indices, by: { blobID[ObjectIdentifier(items[$0].blob)]! }).filter { $0.value.count > 1 }
        if !dupes.isEmpty {
            s += "\nThe same file is placed more than once: "
                + dupes.values.map { g in g.map { "#\(layout.label[$0])" }.sorted().joined(separator: " = ") }.sorted()
                .joined(separator: "; ") + ".\n"
        }
        return s
    }

    // MARK: AI PDF

    /// Page 1: whole board. Then one page per image (four per page past 99 images, to fit PDF page limits),
    /// each with real text describing where it sits, so a model gets both the pixels and the layout.
    private func writeAIPDF(to url: URL, name: String, layout: BoardLayout, images: [BoardJSON.Image],
                            blobID: [ObjectIdentifier: Int], overview: Data?) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).tmp")
        var box = CGRect(x: 0, y: 0, width: 792, height: 612)
        let info: [CFString: Any] = [kCGPDFContextTitle: "RefBoard board: \(name)", kCGPDFContextCreator: "RefBoard"]
        guard let ctx = CGContext(tmp as CFURL, mediaBox: &box, info as CFDictionary) else { throw CocoaError(.fileWriteUnknown) }

        // One JPEG-backed image per blob/gray state, so the PDF embeds each JPEG once and as is.
        var cache: [String: CGImage] = [:]
        var pdfImages: [ObjectIdentifier: CGImage] = [:]
        for it in items {
            let key = "\(ObjectIdentifier(it.blob).hashValue)-\(it.gray)"
            if cache[key] == nil, let d = it.gray ? (it.blob.grayPreviewJPEG ?? it.blob.previewJPEG) : it.blob.previewJPEG {
                cache[key] = Img.jpegBacked(d)
            }
            pdfImages[ObjectIdentifier(it)] = cache[key]
        }

        let margin: CGFloat = 36
        func text(_ lines: [(String, CGFloat, Bool)], in r: CGRect) -> CGFloat {
            let s = NSMutableAttributedString()
            for (i, (t, size, bold)) in lines.enumerated() {
                s.append(NSAttributedString(string: (i > 0 ? "\n" : "") + t, attributes: [
                    .font: bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size),
                    .foregroundColor: NSColor.black,
                ]))
            }
            let h = ceil(s.boundingRect(with: CGSize(width: r.width, height: .greatestFiniteMagnitude),
                                        options: [.usesLineFragmentOrigin]).height)
            Self.withAppKit(ctx) { s.draw(with: CGRect(x: r.minX, y: r.maxY - h, width: r.width, height: h),
                                         options: [.usesLineFragmentOrigin]) }
            return h
        }
        func fit(_ size: CGSize, in r: CGRect) -> CGRect {
            let k = min(r.width / size.width, r.height / size.height)
            let w = size.width * k, h = size.height * k
            return CGRect(x: r.midX - w / 2, y: r.maxY - h, width: w, height: h)
        }

        // Page 1: overview
        ctx.beginPDFPage(nil)
        let content = box.insetBy(dx: margin, dy: margin)
        let h = text([
            ("RefBoard board: \(name)", 18, true),
            ("A reference/mood board of \(items.count) image\(items.count == 1 ? "" : "s") arranged on a canvas. "
                + "This page shows the whole board as laid out; the pink numbers match the pages that follow, which show "
                + "each image larger with its position, size, layer and edits. Larger images were given more space by the user.",
             10, false),
        ], in: content)
        if let overview, let img = Img.jpegBacked(overview) {
            ctx.draw(img, in: fit(CGSize(width: img.width, height: img.height),
                                  in: CGRect(x: content.minX, y: content.minY, width: content.width, height: content.height - h - 12)))
        }
        ctx.endPDFPage()

        // Image pages
        let perPage = items.count > 99 ? 4 : 1
        let cols = perPage == 1 ? 1 : 2
        let usage = Dictionary(grouping: items.indices, by: { blobID[ObjectIdentifier(items[$0].blob)]! })
        for start in stride(from: 0, to: layout.order.count, by: perPage) {
            ctx.beginPDFPage(nil)
            for (slot, i) in layout.order[start ..< min(start + perPage, layout.order.count)].enumerated() {
                let cw = content.width / CGFloat(cols), ch = content.height / CGFloat(cols)
                let cell = CGRect(x: content.minX + CGFloat(slot % cols) * cw,
                                  y: content.maxY - CGFloat(slot / cols + 1) * ch, width: cw, height: ch)
                    .insetBy(dx: perPage == 1 ? 0 : 8, dy: perPage == 1 ? 0 : 8)
                let it = items[i]
                let id = blobID[ObjectIdentifier(it.blob)]!
                let img = images[id - 1]
                let p = layout.position(it.frame)
                let others = usage[id]!.filter { $0 != i }.map { "#\(layout.label[$0])" }.sorted()
                let small: CGFloat = perPage == 1 ? 9.5 : 7.5
                var lines: [(String, CGFloat, Bool)] = [
                    ("Image #\(layout.label[i]) of \(items.count): \(layout.region(it.frame)) of the board", perPage == 1 ? 14 : 10, true),
                    ("Top-left at x \(Self.px(p.x)), y \(Self.px(p.y)) from the board's top-left · shown at "
                        + "\(Self.px(it.frame.width)) × \(Self.px(it.frame.height)) · layer \(i + 1) of \(items.count) (1 = bottom)", small, false),
                    ("Edits shown here: \(Self.edits(it)) · original \(img.pixelWidth.map { "\($0) × \(img.pixelHeight ?? 0) px" } ?? "size unknown")"
                        + " · \(img.file)", small, false),
                    ("Source: \(img.source ?? "unknown")", small, false),
                ]
                if !others.isEmpty { lines.append(("Same image also placed as \(others.joined(separator: ", "))", small, false)) }
                let th = text(lines, in: cell)
                let area = CGRect(x: cell.minX, y: cell.minY, width: cell.width, height: cell.height - th - 8)
                Self.drawItem(it, in: fit(it.frame.size, in: area), ctx, pdf: pdfImages)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        guard rename(tmp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    // MARK: Read

    static func read(_ url: URL) throws -> BoardFile {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { throw BoardError.notBoard }
        return isDir.boolValue ? try readPackage(url) : try readLegacy(url)
    }

    private static func realPath(_ u: URL) -> String? {
        guard let p = realpath(u.path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    private static func readPackage(_ url: URL) throws -> BoardFile {
        let j: BoardJSON
        do { j = try JSONDecoder().decode(BoardJSON.self, from: Data(contentsOf: url.appendingPathComponent("board.json"))) }
        catch { throw BoardError.notBoard }
        // Boards get shared, so never follow a path or link that leads outside the board's own folder.
        guard let root = realPath(url) else { throw BoardError.notBoard }
        var blobs: [Int: Blob] = [:]
        for im in j.images {
            let f = url.appendingPathComponent(im.file)
            guard let real = realPath(f), real.hasPrefix(root + "/"),
                  let d = try? Data(contentsOf: f, options: .alwaysMapped) else { throw BoardError.corrupt }
            blobs[im.id] = Blob(d, source: im.source, file: inode(f).map { (f, $0) })
        }
        let items = try j.items.map { e -> Item in
            guard let b = blobs[e.image] else { throw BoardError.corrupt }
            let it = Item(blob: b, frame: CGRect(x: e.left, y: -e.top - e.height, width: e.width, height: e.height))
            it.flipped = e.flipped
            it.gray = e.grayscale
            return it
        }
        let z = CGFloat(j.camera.zoom)
        return BoardFile(zoom: z > 0 ? z : 1, pan: CGPoint(x: j.camera.panX, y: j.camera.panY), items: items)
    }

    // v1: "REFB" u32 version | f64 zoom, panX, panY | u32 nItems { u32 blob, f64 x y w h, u8 flags } | u32 nBlobs { u64 len, bytes }
    private static func readLegacy(_ url: URL) throws -> BoardFile {
        let d = try Data(contentsOf: url, options: .alwaysMapped)
        var r = Reader(d)
        guard try r.take(4) == Data("REFB".utf8) else { throw BoardError.notBoard }
        guard try r.u32() == 1 else { throw BoardError.corrupt }
        let zoom = CGFloat(try r.f64()), px = try r.f64(), py = try r.f64()
        let n = Int(try r.u32())
        var raw: [(Int, CGRect, UInt8)] = []
        raw.reserveCapacity(n)
        for _ in 0 ..< n {
            let b = Int(try r.u32())
            let rect = CGRect(x: try r.f64(), y: try r.f64(), width: try r.f64(), height: try r.f64())
            raw.append((b, rect, try r.u8()))
        }
        let nb = Int(try r.u32())
        var blobs: [Blob] = []
        for _ in 0 ..< nb { blobs.append(Blob(try r.take(Int(try r.u64())))) }
        let items = try raw.map { (b, rect, flags) -> Item in
            guard b < blobs.count else { throw BoardError.corrupt }
            let it = Item(blob: blobs[b], frame: rect)
            it.flipped = flags & 1 != 0
            it.gray = flags & 2 != 0
            return it
        }
        return BoardFile(zoom: zoom > 0 ? zoom : 1, pan: CGPoint(x: px, y: py), items: items)
    }
}

private struct Reader {
    let d: Data
    var i: Int
    init(_ d: Data) { self.d = d; i = d.startIndex }
    mutating func take(_ n: Int) throws -> Data {
        guard n >= 0, i + n <= d.endIndex else { throw BoardError.corrupt }
        defer { i += n }
        return d[i ..< i + n]
    }
    mutating func u8() throws -> UInt8 { try take(1).first! }
    mutating func u32() throws -> UInt32 { UInt32(littleEndian: try take(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }) }
    mutating func u64() throws -> UInt64 { UInt64(littleEndian: try take(8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }) }
    mutating func f64() throws -> Double { Double(bitPattern: try u64()) }
}
