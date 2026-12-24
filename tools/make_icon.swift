// Generates Icon.icns: dark rounded square with two overlapping geometric shapes.
import AppKit

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let u = s / 1024  // design in a 1024 grid
    // macOS icon body: 824pt rounded square centered, radius ~185
    let body = CGRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: 185 * u, cornerHeight: 185 * u, transform: nil))
    ctx.clip()
    let grad = CGGradient(colorsSpace: nil, colors: [CGColor(srgbRed: 0.16, green: 0.16, blue: 0.18, alpha: 1),
                                                    CGColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1)] as CFArray,
                          locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])

    // Back shape: tilted teal square
    ctx.saveGState()
    ctx.translateBy(x: 430 * u, y: 580 * u)
    ctx.rotate(by: -0.18)
    ctx.setFillColor(CGColor(srgbRed: 0.18, green: 0.78, blue: 0.72, alpha: 1))
    ctx.addPath(CGPath(roundedRect: CGRect(x: -190 * u, y: -190 * u, width: 380 * u, height: 380 * u),
                       cornerWidth: 28 * u, cornerHeight: 28 * u, transform: nil))
    ctx.fillPath()
    ctx.restoreGState()

    // Front shape: coral circle overlapping
    ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.42, blue: 0.33, alpha: 0.95))
    ctx.fillEllipse(in: CGRect(x: 450 * u, y: 230 * u, width: 330 * u, height: 330 * u))

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: dir.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: dir.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
