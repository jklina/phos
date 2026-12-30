// Draws native/Safelight.icns, a darkroom safelight: swift scripts/icon.swift
import AppKit

func color(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func fade(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map { $0.1 } as CFArray, locations: stops.map { $0.0 })!
}

// In a 1024 square, up is up.
func draw(_ c: CGContext) {
    let plate = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0, 0.35))
    c.addPath(plate); c.setFillColor(color(0x1a1a1a)); c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(plate); c.clip()
    c.drawLinearGradient(fade([(0, color(0x141212)), (1, color(0x2e2b2b))]), start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 924), options: [])
    let mid = CGPoint(x: 512, y: 494)
    // The light it throws.
    c.drawRadialGradient(fade([(0, color(0xff3b1f, 0.75)), (0.5, color(0xd0200f, 0.28)), (1, color(0xa01008, 0))]),
                         startCenter: mid, startRadius: 180, endCenter: mid, endRadius: 500, options: [])
    // The stem it hangs from, and the housing.
    c.setFillColor(color(0x0d0c0c)); c.fill(CGRect(x: 484, y: 740, width: 56, height: 184))
    let ring = CGRect(x: mid.x - 270, y: mid.y - 270, width: 540, height: 540)
    c.saveGState()
    c.addEllipse(in: ring); c.clip()
    c.drawLinearGradient(fade([(0, color(0x0c0b0b)), (1, color(0x4a4545))]), start: CGPoint(x: 0, y: ring.minY), end: CGPoint(x: 0, y: ring.maxY), options: [])
    c.restoreGState()
    // The glass.
    let glass = CGRect(x: mid.x - 218, y: mid.y - 218, width: 436, height: 436)
    c.saveGState()
    c.addEllipse(in: glass); c.clip()
    c.drawRadialGradient(fade([(0, color(0xffd9a0)), (0.28, color(0xff8a3c)), (0.65, color(0xec3517)), (1, color(0x9c1208))]),
                         startCenter: CGPoint(x: mid.x, y: mid.y - 20), startRadius: 0, endCenter: mid, endRadius: 224, options: [.drawsAfterEndLocation])
    // A reflection along its upper edge.
    let shine = CGMutablePath()
    c.addEllipse(in: glass.insetBy(dx: 26, dy: 26)); c.clip()
    shine.addEllipse(in: glass.insetBy(dx: 26, dy: 26))
    shine.addEllipse(in: glass.insetBy(dx: 26, dy: 26).offsetBy(dx: 0, dy: -26))
    c.addPath(shine); c.setFillColor(color(0xffffff, 0.2)); c.fillPath(using: .evenOdd)
    c.restoreGState()
    c.restoreGState()
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("Safelight-\(getpid()).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = pt * scale
        let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .high
        c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
        draw(c)
        let name = "icon_\(pt)x\(pt)" + (scale == 2 ? "@2x" : "") + ".png"
        try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
let out = Process()
out.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
out.arguments = ["-c", "icns", set.path, "-o", "native/Safelight.icns"]
try out.run()
out.waitUntilExit()
if out.terminationStatus != 0 { fatalError("iconutil failed") }
