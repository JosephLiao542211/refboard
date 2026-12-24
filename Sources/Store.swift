import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Original encoded image bytes. Shared between duplicates so a board stores each image once.
final class Blob {
    let data: Data
    /// Where the image came from (file name or web URL), recorded so the saved board can tell an AI about it.
    var source: String?
    /// The file inside a saved package holding these bytes, with its inode so a later save can tell it hasn't
    /// been replaced. Lets the next save clone the file instead of rewriting it.
    var file: (URL, UInt64)?
    var validFile: URL? {
        guard let (u, ino) = file, BoardFile.inode(u) == ino else { return nil }
        return u
    }
    /// Small opaque decodes used for overview.jpg and the AI PDF. Cached because boards autosave often.
    var preview: CGImage?
    var previewJPEG: Data?
    var grayPreview: CGImage?
    var grayPreviewJPEG: Data?

    init(_ d: Data, source: String? = nil, file: (URL, UInt64)? = nil) { data = d; self.source = source; self.file = file }

    func ensurePreviews(gray: Bool) {
        if preview == nil, let img = Img.decode(data, maxPixel: 1280) {
            preview = Img.opaque(img)
            previewJPEG = preview.flatMap { Img.jpeg($0) }
        }
        if gray, grayPreview == nil, let p = preview {
            grayPreview = Img.grayscale(p)
            grayPreviewJPEG = grayPreview.flatMap { Img.jpeg($0) }
        }
    }

    var fileExtension: String {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let t = CGImageSourceGetType(src),
              let ext = UTType(t as String)?.preferredFilenameExtension else { return "img" }
        return ext == "jpeg" ? "jpg" : ext
    }
}

let noActions: [String: CAAction] = [
    "position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "transform": NSNull(),
    "backgroundColor": NSNull(), "sublayers": NSNull(), "hidden": NSNull(), "path": NSNull(),
    "frame": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull(), "string": NSNull(),
]

func instant(_ f: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    f()
    CATransaction.commit()
}

final class Item: Hashable {
    let blob: Blob
    var frame: CGRect          // world space, y-up
    var flipped = false
    var gray = false
    var image: CGImage?
    var grayImage: CGImage?
    var loading = false
    var failed = false
    let layer = CALayer()

    init(blob: Blob, frame: CGRect) {
        self.blob = blob
        self.frame = frame
        layer.contentsGravity = .resize
        layer.minificationFilter = .trilinear   // GPU mipmaps: zoomed-out images stay cheap & smooth
        layer.magnificationFilter = .linear
        layer.actions = noActions
    }

    func clone(offset: CGFloat) -> Item {
        let n = Item(blob: blob, frame: frame.offsetBy(dx: offset, dy: -offset))
        n.flipped = flipped; n.gray = gray; n.image = image; n.grayImage = grayImage
        return n
    }

    func sync() {
        layer.bounds = CGRect(origin: .zero, size: frame.size)
        layer.position = CGPoint(x: frame.midX, y: frame.midY)
        layer.transform = flipped ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
        let img = gray ? (grayImage ?? image) : image
        layer.contents = img
        layer.backgroundColor = img != nil ? nil
            : failed ? CGColor(red: 0.45, green: 0.15, blue: 0.15, alpha: 1)
            : CGColor(gray: 0.22, alpha: 1)
    }

    static func == (a: Item, b: Item) -> Bool { a === b }
    func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }
}

// MARK: - Image decoding (ImageIO, off main thread)

enum Img {
    static let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = ProcessInfo.processInfo.activeProcessorCount
        q.qualityOfService = .userInitiated
        return q
    }()

    /// Reads only the header — microseconds, even for huge files.
    static func size(_ d: Data) -> CGSize? {
        guard let src = CGImageSourceCreateWithData(d as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int,
              let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        let o = p[kCGImagePropertyOrientation] as? Int ?? 1
        return o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    static func decode(_ d: Data, maxPixel: Int = 8192) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    static func grayscale(_ img: CGImage) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage()
    }

    static func png(_ img: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, img, nil)
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }

    /// Returns data ImageIO can decode: passes through bitmaps, rasterizes SVG to PNG.
    static func normalize(_ d: Data) -> Data? {
        if size(d) != nil { return d }
        if isSVG(d) { return rasterizeSVG(d) }
        return nil
    }

    static func isSVG(_ d: Data) -> Bool {
        guard let s = String(data: d.prefix(4096), encoding: .utf8)?.lowercased() else { return false }
        return s.contains("<svg") && !s.contains("<html")
    }

    static func rasterizeSVG(_ d: Data, maxSide: CGFloat = 2048) -> Data? {
        guard let img = NSImage(data: d), img.size.width > 0, img.size.height > 0 else { return nil }
        let k = maxSide / max(img.size.width, img.size.height)
        let w = max(1, Int(img.size.width * k)), h = max(1, Int(img.size.height * k))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// Flattens transparency onto white so the image can be stored as JPEG.
    static func opaque(_ img: CGImage) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: img.width, height: img.height))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage()
    }

    static func jpeg(_ img: CGImage, quality: Double = 0.8) -> Data? {
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }

    /// A CGImage still backed by its JPEG bytes, so a PDF context can embed them without re-encoding.
    static func jpegBacked(_ d: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// Pasted screenshots arrive as huge uncompressed TIFF — store as PNG instead.
    static func reencodePNG(_ d: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(d as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return png(img)
    }
}
