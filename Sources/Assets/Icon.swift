import AppKit

let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
    let tile = NSBezierPath(roundedRect: NSRect(x: 80, y: 80, width: 864, height: 864), xRadius: 205, yRadius: 205)
    NSGradient(starting: NSColor(srgbRed: 0.12, green: 0.50, blue: 0.49, alpha: 1),
               ending: NSColor(srgbRed: 0.07, green: 0.28, blue: 0.34, alpha: 1))?.draw(in: tile, angle: 285)
    let body = NSBezierPath(roundedRect: NSRect(x: 234, y: 274, width: 556, height: 375), xRadius: 53, yRadius: 53)
    NSColor(srgbRed: 0.84, green: 0.96, blue: 0.92, alpha: 1).setFill()
    body.fill()
    let lid = NSBezierPath(roundedRect: NSRect(x: 205, y: 611, width: 614, height: 141), xRadius: 44, yRadius: 44)
    NSColor(srgbRed: 0.96, green: 1, blue: 0.99, alpha: 1).setFill()
    lid.fill()
    let zipper = NSBezierPath(roundedRect: NSRect(x: 494, y: 414, width: 35, height: 195), xRadius: 14, yRadius: 14)
    NSColor(srgbRed: 0.13, green: 0.43, blue: 0.43, alpha: 1).setFill()
    zipper.fill()
    for i in 0..<6 {
        let tooth = NSBezierPath(roundedRect: NSRect(x: i.isMultiple(of: 2) ? 478 : 503, y: 453 + 26 * i,
                                                     width: 43, height: 11), xRadius: 5, yRadius: 5)
        tooth.fill()
    }
    let pull = NSBezierPath(roundedRect: NSRect(x: 473, y: 330, width: 78, height: 111), xRadius: 21, yRadius: 21)
    pull.lineWidth = 18
    NSColor(srgbRed: 0.13, green: 0.43, blue: 0.43, alpha: 1).setStroke()
    pull.stroke()
    return true
}
let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
