// Draws the app icon: a dark navy field, a bold white prompt chevron, and beside it a short sound
// wave of rounded bars in blue rising to cyan.
// Usage: swift tools/icon.swift <output.png>   (1024 x 1024, no transparency)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let s = CGFloat(size)
let space = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

// Field: dark navy, a little lighter toward the top.
let field = [CGColor(red: 0.03, green: 0.06, blue: 0.16, alpha: 1), CGColor(red: 0.06, green: 0.11, blue: 0.27, alpha: 1)] as CFArray
ctx.drawLinearGradient(CGGradient(colorsSpace: space, colors: field, locations: [0, 1])!,
                       start: .zero, end: CGPoint(x: 0, y: s), options: [])

// Prompt chevron ">" in bold white, left of centre.
let cx: CGFloat = 0.235 * s, cy: CGFloat = 0.5 * s
let arm: CGFloat = 0.20 * s, reach: CGFloat = 0.17 * s
let chevron = CGMutablePath()
chevron.move(to: CGPoint(x: cx - reach / 2, y: cy + arm))
chevron.addLine(to: CGPoint(x: cx + reach / 2, y: cy))
chevron.addLine(to: CGPoint(x: cx - reach / 2, y: cy - arm))
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.setLineWidth(0.1 * s)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.addPath(chevron)
ctx.strokePath()

// Sound wave: five rounded bars rising, blue at the bottom to cyan at the top of each bar's own colour step.
let heights: [CGFloat] = [0.16, 0.30, 0.46, 0.62, 0.40]
let colors: [CGColor] = [
    CGColor(red: 0.20, green: 0.40, blue: 1.00, alpha: 1),
    CGColor(red: 0.16, green: 0.52, blue: 1.00, alpha: 1),
    CGColor(red: 0.10, green: 0.65, blue: 1.00, alpha: 1),
    CGColor(red: 0.08, green: 0.78, blue: 0.98, alpha: 1),
    CGColor(red: 0.20, green: 0.92, blue: 0.95, alpha: 1),
]
let barW: CGFloat = 0.07 * s, gap: CGFloat = 0.032 * s
var x = 0.415 * s
for (i, h) in heights.enumerated() {
    let bh = h * s
    let r = CGRect(x: x, y: (s - bh) / 2, width: barW, height: bh)
    ctx.setFillColor(colors[i])
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
    ctx.fillPath()
    x += barW + gap
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
precondition(CGImageDestinationFinalize(dest))
