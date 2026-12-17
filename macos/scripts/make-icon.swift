// Draws the app icon (two linked notes on blue) at every size macOS asks for
// and writes the PNGs into the asset catalog. Run it after changing the design:
//
//   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
//     xcrun swift macos/scripts/make-icon.swift
import AppKit
import SwiftUI

let iconSet = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("NoteMap/Assets.xcassets/AppIcon.appiconset")
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

let blue = 0x061c8a

/// A rounded rectangle with the continuous corners macOS uses.
func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

/// Draws on a 1024-point canvas with a top-left origin.
func render(pixels: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: scale, y: -scale)

    /// Fills a path with a drop shadow. Shadow sizes are in pixels, not
    /// canvas points, so they are scaled by hand.
    func fill(_ path: CGPath, _ color: CGColor, shadow: CGColor, drop: CGFloat, blur: CGFloat) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -drop * scale), blur: blur * scale, color: shadow)
        ctx.addPath(path)
        ctx.setFillColor(color)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // The tile, one flat blue, on the standard macOS icon grid.
    let tile = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 185)
    fill(tile, rgb(blue), shadow: rgb(0, 0.28), drop: 12, blur: 28)

    // The fine detail turns to mush at 32 px and below, so simplify there.
    let small = pixels <= 32

    // The link between the two notes.
    ctx.move(to: CGPoint(x: 560, y: 352))
    ctx.addCurve(to: CGPoint(x: 664, y: 520), control1: CGPoint(x: 640, y: 352),
                 control2: CGPoint(x: 664, y: 420))
    ctx.setStrokeColor(rgb(0xffffff))
    ctx.setLineWidth(small ? 56 : 38)
    ctx.setLineCap(.round)
    ctx.strokePath()

    for note in [CGRect(x: 232, y: 252, width: 344, height: 252), CGRect(x: 448, y: 520, width: 344, height: 252)] {
        fill(rounded(note, 52), rgb(0xffffff), shadow: rgb(0, 0.35), drop: 10, blur: 30)

        let lines: [(rect: CGRect, color: Int)] = small
            ? [(CGRect(x: note.minX + 64, y: note.midY - 30, width: 216, height: 60), blue)]
            : [(CGRect(x: note.minX + 54, y: note.minY + 78, width: 236, height: 30), blue),
               (CGRect(x: note.minX + 54, y: note.minY + 146, width: 180, height: 30), 0x9ba4d0)]
        for line in lines {
            ctx.addPath(rounded(line.rect, line.rect.height / 2))
            ctx.setFillColor(rgb(line.color))
            ctx.fillPath()
        }
    }
    return ctx.makeImage()!
}

for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let image = NSBitmapImageRep(cgImage: render(pixels: points * factor))
        let file = iconSet.appendingPathComponent("icon_\(points)x\(points)@\(factor)x.png")
        try image.representation(using: .png, properties: [:])!.write(to: file)
    }
}
print("Wrote the app icon to \(iconSet.path)")
