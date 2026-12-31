// Draws native/Phos.icns, an eclipse whose light splits into its colors: swift -O scripts/icon.swift
// The light is added up from 41 wavelengths, each bent a little differently: white where they overlap, colors at the
// edges. Lengths are in a 1024 square, y down.
import AppKit

let size = 1024, waves = 41
typealias RGB = SIMD3<Double>
func ramp(_ v: Double) -> Double { 1 / (1 + exp(-min(max(v, -40), 40))) }
func unit(_ v: Double) -> Double { min(max(v, 0), 1) }
func bell(_ l: Double, _ mid: Double, _ below: Double, _ above: Double) -> Double { let t = (l - mid) / (l < mid ? below : above); return exp(-0.5 * t * t) }

// Each wavelength's color in linear sRGB, from the eye's response (Wyman, Sloan and Shirley's fit). Together they are white.
var colors = (0..<waves).map { i -> RGB in
    let l = 425 + 210 * Double(i) / Double(waves - 1)
    let x = 1.056 * bell(l, 599.8, 37.9, 31) + 0.362 * bell(l, 442, 16, 26.7) - 0.065 * bell(l, 501.1, 20.4, 26.2)
    let y = 0.821 * bell(l, 568.8, 46.9, 40.5) + 0.286 * bell(l, 530.9, 16.3, 31.1)
    let z = 1.217 * bell(l, 437, 11.8, 36) + 0.681 * bell(l, 459, 26, 13.8)
    let c = RGB(3.2406 * x - 1.5372 * y - 0.4986 * z, -0.9689 * x + 1.8758 * y + 0.0415 * z, 0.0557 * x - 0.2040 * y + 1.0570 * z)
    return RGB(max(c.x, -0.05), max(c.y, -0.05), max(c.z, -0.05))
}
let all = colors.reduce(RGB(), +)
colors = colors.map { $0 / all }

// The light at a place, linear.
func light(_ x: Double, _ y: Double) -> RGB {
    let dx = x - 512, dy = y - 512, r = hypot(dx, dy)
    let side = pow((1 + cos(atan2(-dy, dx) - .pi / 4)) / 2, 2.2)   // 1 at the upper right, where the sun comes out
    var sum = RGB()
    for i in 0..<waves {
        let s = 2 * Double(i) / Double(waves - 1) - 1              // -1 violet, 1 red
        let d = 278 + s * (8 + 16 * (1 - side)) - r                // how far inside the sun's edge
        let moon = hypot(dx + 21 - s * 5, dy - 21 + s * 5) - 261   // how far outside the moon's
        var v = ramp(d / (3.2 + 3 * (1 - side))) * exp(-max(d, 0) / (26 + 60 * side)) * (30 / (max(d, 0) + 10)).squareRoot()
        v *= (0.2 + 2.8 * side) * ramp(moon / 3)
        v += 0.11 * exp(-max(-d, 0) / (26 + 34 * side - 10 * s)) * pow(side, 1.6) * ramp(-d / 6)
        sum += v * colors[i]
    }
    return sum
}

// How far outside the plate, a rounded square, a place is.
func outside(_ x: Double, _ y: Double) -> Double {
    let qx = abs(x - 512) - 412 + 186, qy = abs(y - 512) - 412 + 186
    return hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - 186
}

var px = [UInt8](repeating: 255, count: size * size * 4)
px.withUnsafeMutableBufferPointer { out in
    let out = UncheckedSendableBox(out)
    DispatchQueue.concurrentPerform(iterations: size) { row in
        for col in 0..<size {
            let x = Double(col) + 0.5, y = Double(row) + 0.5, l = light(x, y), v = unit(1 - hypot(x - 512, y - 512) / 700)
            let L = RGB(max(l.x, 0), max(l.y, 0), max(l.z, 0)) * 1.5 + RGB(0.0045, 0.0055, 0.0085) * (0.5 + 1.4 * v)
            let top = L.max()
            var c = L / max(top, 1e-6) * (1 - exp(-top))
            c += (RGB(repeating: 1) - c) * unit((top - 1.1) / 2.6)      // the brightest burns out to white
            let d = outside(x, y), rim = (unit(0.5 - d) - unit(0.5 - d - 6)) * (0.10 + 0.14 * unit((560 - y) / 460))
            let grain = Double((col &* 73 &+ row &* 151 &+ (col ^ row) &* 37) & 255) / 256   // against bands in the dark
            for k in 0..<3 {
                let t = unit(c[k]), g = t <= 0.0031308 ? t * 12.92 : 1.055 * pow(t, 1 / 2.4) - 0.055
                out.value[(row * size + col) * 4 + k] = UInt8(min((g + (1 - g) * rim) * 255 + grain * 0.99, 255))
            }
        }
    }
}
struct UncheckedSendableBox<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func canvas(_ px: Int) -> CGContext {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    return c
}
let picture = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4, space: space,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
let whole = canvas(size), square = CGRect(x: 0, y: 0, width: size, height: size)
let plate = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
whole.saveGState()
whole.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35))
whole.addPath(plate); whole.setFillColor(CGColor(srgbRed: 0.05, green: 0.06, blue: 0.08, alpha: 1)); whole.fillPath()
whole.restoreGState()
whole.addPath(plate); whole.clip()
whole.draw(picture, in: square)
let icon = whole.makeImage()!

let set = FileManager.default.temporaryDirectory.appendingPathComponent("Phos-\(getpid()).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let c = canvas(pt * scale)
        c.draw(icon, in: CGRect(x: 0, y: 0, width: pt * scale, height: pt * scale))
        let name = "icon_\(pt)x\(pt)" + (scale == 2 ? "@2x" : "") + ".png"
        try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
let out = Process()
out.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
out.arguments = ["-c", "icns", set.path, "-o", "native/Phos.icns"]
try out.run()
out.waitUntilExit()
if out.terminationStatus != 0 { fatalError("iconutil failed") }
