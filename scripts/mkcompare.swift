import AppKit
// Side-by-side comparison composite: swift mkcompare.swift <leftPNG> <rightPNG> <outPNG>
// Scales both to a common height with titles. Used to compare SL Cover Flow (target) vs our render.
let a = CommandLine.arguments
guard a.count >= 4, let L = NSImage(contentsOfFile: a[1]), let R = NSImage(contentsOfFile: a[2]) else {
    FileHandle.standardError.write("usage: mkcompare <left> <right> <out> (or a source failed to load)\n".data(using: .utf8)!); exit(1)
}
let H: CGFloat = 840, gap: CGFloat = 30, pad: CGFloat = 20, labelH: CGFloat = 40
func sz(_ i: NSImage) -> NSSize { NSSize(width: i.size.width * H / i.size.height, height: H) }
let sL = sz(L), sR = sz(R)
let W = pad*2 + sL.width + gap + sR.width
let totalH = pad*2 + labelH + H
let out = NSImage(size: NSSize(width: W, height: totalH))
out.lockFocus()
NSColor(white: 0.12, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: W, height: totalH).fill()
L.draw(in: NSRect(x: pad, y: pad, width: sL.width, height: H))
R.draw(in: NSRect(x: pad + sL.width + gap, y: pad, width: sR.width, height: H))
let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.white, .font: NSFont.boldSystemFont(ofSize: 22)]
("Snow Leopard 10.6 — TARGET" as NSString).draw(at: NSPoint(x: pad, y: pad + H + 6), withAttributes: attrs)
("TenPointSix — CURRENT" as NSString).draw(at: NSPoint(x: pad + sL.width + gap, y: pad + H + 6), withAttributes: attrs)
out.unlockFocus()
guard let tiff = out.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else { exit(2) }
try! png.write(to: URL(fileURLWithPath: a[3]))
print("wrote \(a[3])")
