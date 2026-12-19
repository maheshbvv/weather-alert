import AppKit
import CoreGraphics
import Foundation

// Draws the Climate Alert app icon at 1024x1024.
// Blue rounded square, white cloud, and an icy snowflake.
// Usage: swift scripts/make-icon.swift assets/AppIcon-1024.png

let output = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "assets/AppIcon-1024.png"

let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Could not create the drawing context")
}

ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)
ctx.setAllowsAntialiasing(true)
ctx.interpolationQuality = .high

func cgColor(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255
    let g = CGFloat((hex >> 8) & 0xFF) / 255
    let b = CGFloat(hex & 0xFF) / 255
    return CGColor(colorSpace: colorSpace, components: [r, g, b, alpha])!
}

// Rounded square, Apple-style icon margins.
let tile = CGRect(x: 92, y: 92, width: 840, height: 840)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 190, cornerHeight: 190, transform: nil)

ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()

// Blue gradient background.
let background = CGGradient(
    colorsSpace: colorSpace,
    colors: [cgColor(0x3FA2F7), cgColor(0x1E63C8), cgColor(0x164A9E)] as CFArray,
    locations: [0, 0.58, 1]
)!
ctx.drawLinearGradient(
    background,
    start: CGPoint(x: 180, y: 120),
    end: CGPoint(x: 880, y: 940),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)

// Soft top-left light.
let highlight = CGGradient(
    colorsSpace: colorSpace,
    colors: [cgColor(0xFFFFFF, 0.28), cgColor(0xFFFFFF, 0)] as CFArray,
    locations: [0, 1]
)!
ctx.drawRadialGradient(
    highlight,
    startCenter: CGPoint(x: 300, y: 160),
    startRadius: 0,
    endCenter: CGPoint(x: 300, y: 160),
    endRadius: 700,
    options: []
)

// Cloud: several translucent-white circles, then a white body.
let white = cgColor(0xFFFFFF)

func fillEllipse(cx: CGFloat, cy: CGFloat, r: CGFloat, color: CGColor) {
    ctx.setFillColor(color)
    ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
}

// Soft shadow under the cloud.
ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 34, color: cgColor(0x0A2A5C, 0.30))
fillEllipse(cx: 352, cy: 505, r: 112, color: white)
fillEllipse(cx: 512, cy: 425, r: 150, color: white)
fillEllipse(cx: 650, cy: 498, r: 106, color: white)
ctx.setFillColor(white)
ctx.addPath(CGPath(roundedRect: CGRect(x: 252, y: 498, width: 508, height: 132), cornerWidth: 66, cornerHeight: 66, transform: nil))
ctx.fillPath()
ctx.setShadow(offset: .zero, blur: 0, color: nil)

// A light blue shade on the bottom of the cloud.
ctx.saveGState()
let cloudClip = CGMutablePath()
cloudClip.addEllipse(in: CGRect(x: 352 - 112, y: 505 - 112, width: 224, height: 224))
cloudClip.addEllipse(in: CGRect(x: 512 - 150, y: 425 - 150, width: 300, height: 300))
cloudClip.addEllipse(in: CGRect(x: 650 - 106, y: 498 - 106, width: 212, height: 212))
cloudClip.addRoundedRect(in: CGRect(x: 252, y: 498, width: 508, height: 132), cornerWidth: 66, cornerHeight: 66)
ctx.addPath(cloudClip)
ctx.clip()
let cloudShade = CGGradient(
    colorsSpace: colorSpace,
    colors: [cgColor(0xCFE8FF, 0), cgColor(0xBFE0FF, 0.55)] as CFArray,
    locations: [0.45, 1]
)!
ctx.drawLinearGradient(
    cloudShade,
    start: CGPoint(x: 512, y: 470),
    end: CGPoint(x: 512, y: 630),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)
ctx.restoreGState()

// Snowflake under the cloud.
let snowCenter = CGPoint(x: 512, y: 735)
let snowRadius: CGFloat = 86
let branchLength: CGFloat = 30
ctx.setStrokeColor(cgColor(0xE6F6FF))
ctx.setLineWidth(17)
ctx.setLineCap(.round)

func point(_ center: CGPoint, _ angle: CGFloat, _ distance: CGFloat) -> CGPoint {
    CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
}

for arm in 0..<6 {
    let angle = CGFloat(arm) * .pi / 3 + .pi / 2
    ctx.move(to: snowCenter)
    ctx.addLine(to: point(snowCenter, angle, snowRadius))
    for factor in [CGFloat(0.55), 0.80] {
        let anchor = point(snowCenter, angle, snowRadius * factor)
        for side in [CGFloat(-1), 1] {
            let branchAngle = angle + side * (.pi / 3)
            ctx.move(to: anchor)
            ctx.addLine(to: point(anchor, branchAngle, branchLength))
        }
    }
    ctx.strokePath()
}

ctx.restoreGState()

guard let image = ctx.makeImage() else {
    fatalError("Could not make the icon image")
}
let rep = NSBitmapImageRep(cgImage: image)
guard let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("Could not encode the icon PNG")
}
try png.write(to: URL(fileURLWithPath: output))
print("Wrote \(output)")
