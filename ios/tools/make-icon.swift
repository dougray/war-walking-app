#!/usr/bin/env swift
// Generates WarWalker's app icons ("Night Radar"): a radar scope on the navy
// gradient with a green sweep, band-coloured blips and a running figure.
//
//   cd ios && swift tools/make-icon.swift
//
// Writes:
//   App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png           (iPhone, opaque)
//   Watch/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png         (watch, opaque; watchOS masks it round)
//   ScannerMac/Assets.xcassets/AppIcon.appiconset/mac-*.png           (macOS sizes, rounded tile with margin)
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let bgTop: UInt32 = 0x070B14, bgBottom: UInt32 = 0x0B1424
let green: UInt32 = 0x3DFFA2, cyan: UInt32 = 0x36D6FF
let band24: UInt32 = 0x4DA3FF, band5: UInt32 = 0x2EE6C9, band6: UInt32 = 0xB57BFF, bandBLE: UInt32 = 0xFF9F43
let gold: UInt32 = 0xFFD84D

/// Draws the icon artwork into `ctx` filling a `s`×`s` square at the origin (y up).
func drawArtwork(_ ctx: CGContext, size s: CGFloat) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    // Background gradient (top → bottom; CG's y axis points up).
    let bg = CGGradient(colorsSpace: space, colors: [rgb(bgTop), rgb(bgBottom)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])

    let c = CGPoint(x: s / 2, y: s / 2)
    let R = s * 0.40
    // Soft green glow behind the scope.
    let glow = CGGradient(colorsSpace: space, colors: [rgb(green, 0.20), rgb(green, 0.0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: c, startRadius: 0, endCenter: c, endRadius: R * 1.25, options: [])

    // Scope face
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - R, y: c.y - R, width: 2 * R, height: 2 * R))
    ctx.clip()
    let face = CGGradient(colorsSpace: space, colors: [rgb(0x0F2A2A), rgb(0x08101E)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(face, startCenter: c, startRadius: 0, endCenter: c, endRadius: R, options: [])

    // Sweep wedge: thin slices fading in toward the leading edge.
    // Angles: clockwise from north. Leading edge at 50°, tail 80° long.
    let lead = 50.0 * .pi / 180, tail = 80.0 * .pi / 180
    let slices = 160
    for i in 0..<slices {
        let t0 = Double(i) / Double(slices), t1 = Double(i + 1) / Double(slices)
        let a0 = lead - tail + tail * t0, a1 = lead - tail + tail * t1
        let p = CGMutablePath()
        p.move(to: c)
        // Convert compass angle to CG angle (counter-clockwise from +x): θ = 90° - a
        p.addArc(center: c, radius: R, startAngle: CGFloat(.pi / 2 - a0), endAngle: CGFloat(.pi / 2 - a1), clockwise: true)
        p.closeSubpath()
        ctx.addPath(p)
        ctx.setFillColor(rgb(green, CGFloat(pow(t1, 1.6) * 0.62)))
        ctx.fillPath()
    }
    ctx.restoreGState()

    // Rings + crosshair
    ctx.setLineCap(.round)
    for (r, w, a) in [(0.36, s * 0.008, 0.30), (0.68, s * 0.008, 0.30)] as [(CGFloat, CGFloat, CGFloat)] {
        ctx.setStrokeColor(rgb(green, a)); ctx.setLineWidth(w)
        ctx.strokeEllipse(in: CGRect(x: c.x - R * r, y: c.y - R * r, width: 2 * R * r, height: 2 * R * r))
    }
    ctx.setStrokeColor(rgb(green, 0.16)); ctx.setLineWidth(s * 0.006)
    ctx.move(to: CGPoint(x: c.x - R, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + R, y: c.y))
    ctx.move(to: CGPoint(x: c.x, y: c.y - R)); ctx.addLine(to: CGPoint(x: c.x, y: c.y + R))
    ctx.strokePath()
    // Outer ring, bright
    ctx.setStrokeColor(rgb(green, 0.95)); ctx.setLineWidth(s * 0.022)
    ctx.setShadow(offset: .zero, blur: s * 0.03, color: rgb(green, 0.8))
    ctx.strokeEllipse(in: CGRect(x: c.x - R, y: c.y - R, width: 2 * R, height: 2 * R))
    // Leading edge of the sweep
    let edge = CGPoint(x: c.x + CGFloat(sin(lead)) * R, y: c.y + CGFloat(cos(lead)) * R)
    ctx.setLineWidth(s * 0.014)
    ctx.move(to: c); ctx.addLine(to: edge); ctx.strokePath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)

    // Blips (compass angle, radius share, colour, size)
    let blips: [(Double, CGFloat, UInt32, CGFloat)] = [
        (28, 0.80, band24, 0.040),
        (118, 0.62, bandBLE, 0.036),
        (205, 0.78, band6, 0.038),
        (300, 0.56, band5, 0.036),
        (36, 0.44, gold, 0.030),
    ]
    for (deg, r, col, d) in blips {
        let a = deg * .pi / 180
        let p = CGPoint(x: c.x + CGFloat(sin(a)) * R * r, y: c.y + CGFloat(cos(a)) * R * r)
        let gr = s * d * 2.4
        let g = CGGradient(colorsSpace: space, colors: [rgb(col, 0.65), rgb(col, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: gr, options: [])
        ctx.setFillColor(rgb(col))
        let dr = s * d
        ctx.fillEllipse(in: CGRect(x: p.x - dr, y: p.y - dr, width: 2 * dr, height: 2 * dr))
    }

    // Running figure (SF Symbol), white with a dark halo so it reads on the sweep.
    let config = NSImage.SymbolConfiguration(pointSize: s * 0.36, weight: .heavy)
    if let sym = NSImage(systemSymbolName: "figure.run", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        var rect = CGRect(origin: .zero, size: sym.size)
        if let cg = sym.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
            let h = s * 0.40
            let w = h * CGFloat(cg.width) / CGFloat(cg.height)
            let r = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
            // Tint: draw as mask.
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: s * 0.035, color: rgb(bgTop, 0.95))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.clip(to: r, mask: cg)
            let fig = CGGradient(colorsSpace: space, colors: [rgb(0xFFFFFF), rgb(0xD8FFF0)] as CFArray, locations: [0, 1])!
            ctx.drawLinearGradient(fig, start: CGPoint(x: 0, y: r.maxY), end: CGPoint(x: 0, y: r.minY), options: [])
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
    }
}

func render(size px: Int, mac: Bool) -> CGImage {
    let s = CGFloat(px)
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: mac ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.interpolationQuality = .high
    if mac {
        // macOS grid: 824/1024 rounded tile, centred, with a soft drop shadow.
        let inset = s * 100 / 1024
        let tile = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
        let path = CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.02, color: rgb(0x000000, 0.45))
        ctx.addPath(path); ctx.setFillColor(rgb(bgTop)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        ctx.translateBy(x: tile.minX, y: tile.minY)
        drawArtwork(ctx, size: tile.width)
        ctx.restoreGState()
    } else {
        drawArtwork(ctx, size: s)
    }
    return ctx.makeImage()!
}

func write(_ img: CGImage, to path: String) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    print("wrote \(path)")
}

let root = FileManager.default.currentDirectoryPath
let ios = render(size: 1024, mac: false)
write(ios, to: "\(root)/App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png")
write(ios, to: "\(root)/Watch/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png")
for (pt, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let px = pt * scale
    write(render(size: px, mac: true), to: "\(root)/ScannerMac/Assets.xcassets/AppIcon.appiconset/mac-\(pt)@\(scale)x.png")
}
if CommandLine.arguments.contains("--preview") {
    // Small previews to check legibility at home-screen sizes.
    let tmp = CommandLine.arguments.last!
    for px in [60, 120] { write(render(size: px, mac: false), to: "\(tmp)/icon-\(px).png") }
}
