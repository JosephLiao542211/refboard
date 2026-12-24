// Checks saving and opening boards on the Mac. Run through tools/test_board.sh.
import AppKit

func check(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "FAILED", what); if !ok { failures += 1 } }
var failures = 0

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("refboard-test-\(UUID().uuidString)")
try fm.createDirectory(at: dir, withIntermediateDirectories: true)
let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
let board = dir.appendingPathComponent("Test.refb"), json = board.appendingPathComponent("board.json")
let item = Item(blob: Blob(png, source: "dot.png"), frame: CGRect(x: 10, y: 20, width: 30, height: 40))
item.flipped = true
try BoardFile(zoom: 2, pan: .zero, items: [item]).write(to: board)

let back = try BoardFile.read(board)
check(back.items.count == 1 && back.items[0].frame == item.frame && back.items[0].flipped && back.items[0].blob.data == png, "a saved board opens unchanged")
let link = dir.appendingPathComponent("Link.refb")
try fm.createSymbolicLink(at: link, withDestinationURL: board)
check((try? BoardFile.read(link))?.items.count == 1, "a board opens through a link to it")

// A tampered board must not be able to pull in files from outside its own folder.
let secret = dir.appendingPathComponent("secret.png")
try png.write(to: secret)
let original = try String(contentsOf: json, encoding: .utf8)
try fm.createSymbolicLink(at: board.appendingPathComponent("images/link.png"), withDestinationURL: secret)
for path in ["../secret.png", "images/../../secret.png", "images/link.png"] {
    try original.replacingOccurrences(of: "images/001-dot.png", with: path).write(to: json, atomically: true, encoding: .utf8)
    check((try? BoardFile.read(board)) == nil, "refuses \(path)")
}
try? fm.removeItem(at: dir)
exit(failures == 0 ? 0 : 1)
