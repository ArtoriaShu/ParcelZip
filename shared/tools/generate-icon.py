#!/usr/bin/env python3
"""Generate ParcelZip's A1 minimalist line-art (素纸墨线包裹) macOS AppIcon.icns."""

import os
import pathlib
import shutil
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
OUTPUT_ICNS = ROOT / "macos" / "Resources" / "AppIcon.icns"

SWIFT_RENDERER = r"""
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: render <output.png>\n", stderr)
    exit(1)
}
let outputPath = CommandLine.arguments[1]
let size: CGFloat = 1024

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(size),
    pixelsHigh: Int(size),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("Failed to create bitmap\n", stderr)
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }
NSGraphicsContext.current = nsCtx
let ctx = nsCtx.cgContext
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)
ctx.interpolationQuality = .high

// Flip coordinate system to match SVG top-left origin (0,0 at top-left)
ctx.translateBy(x: 0, y: size)
ctx.scaleBy(x: 1, y: -1)

func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(red: r, green: g, blue: b, alpha: alpha)
}

// 1. macOS Squircle Base with soft ambient drop shadow
let plateRect = CGRect(x: 88, y: 88, width: 848, height: 848)
let platePath = CGPath(roundedRect: plateRect, cornerWidth: 192, cornerHeight: 192, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: color(0x1C1C1E, alpha: 0.16))
ctx.addPath(platePath)
ctx.setFillColor(color(0xFCFCFA))
ctx.fillPath()
ctx.restoreGState()

// Warm ceramic-paper vertical gradient inside squircle
ctx.saveGState()
ctx.addPath(platePath)
ctx.clip()
let cs = CGColorSpaceCreateDeviceRGB()
let gradColors = [color(0xFCFCFA), color(0xF0EFE9)] as CFArray
if let grad = CGGradient(colorsSpace: cs, colors: gradColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: 512, y: 88),
        end: CGPoint(x: 512, y: 936),
        options: []
    )
}
ctx.restoreGState()

// Subtle paper hairline border
ctx.saveGState()
ctx.addPath(platePath)
ctx.setStrokeColor(color(0xE3E1D8))
ctx.setLineWidth(4)
ctx.strokePath()
ctx.restoreGState()

// 2. Minimalist Monoline Isometric Parcel (#1D1D1F, stroke 34)
ctx.saveGState()
ctx.setStrokeColor(color(0x1D1D1F))
ctx.setLineWidth(34)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

let hex = CGMutablePath()
hex.move(to: CGPoint(x: 512, y: 248))
hex.addLine(to: CGPoint(x: 742, y: 374))
hex.addLine(to: CGPoint(x: 742, y: 644))
hex.addLine(to: CGPoint(x: 512, y: 770))
hex.addLine(to: CGPoint(x: 282, y: 644))
hex.addLine(to: CGPoint(x: 282, y: 374))
hex.closeSubpath()
ctx.addPath(hex)
ctx.strokePath()

// Inner Y-fold seams
ctx.beginPath()
ctx.move(to: CGPoint(x: 282, y: 374))
ctx.addLine(to: CGPoint(x: 512, y: 500))
ctx.addLine(to: CGPoint(x: 742, y: 374))
ctx.strokePath()

ctx.beginPath()
ctx.move(to: CGPoint(x: 512, y: 500))
ctx.addLine(to: CGPoint(x: 512, y: 770))
ctx.strokePath()
ctx.restoreGState()

// 3. Vermilion Minimalist Zipper Seam & Pull Tab (#E85D3F)
ctx.saveGState()
ctx.setStrokeColor(color(0xE85D3F))
ctx.setFillColor(color(0xE85D3F))
ctx.setLineWidth(26)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

// Staggered minimalist zipper dots across top face (matching SVG dasharray 1 46)
func drawZipperDots(from p0: CGPoint, to p1: CGPoint, step: CGFloat) {
    let dx = p1.x - p0.x
    let dy = p1.y - p0.y
    let dist = hypot(dx, dy)
    var d: CGFloat = 0
    while d <= dist {
        let t = d / dist
        let pt = CGPoint(x: p0.x + dx * t, y: p0.y + dy * t)
        ctx.beginPath()
        ctx.move(to: pt)
        ctx.addLine(to: CGPoint(x: pt.x + 0.5, y: pt.y + 0.27))
        ctx.strokePath()
        d += step
    }
}
drawZipperDots(from: CGPoint(x: 397, y: 311), to: CGPoint(x: 627, y: 437), step: 47)
drawZipperDots(from: CGPoint(x: 417, y: 299), to: CGPoint(x: 647, y: 425), step: 47)

// Connector stem down front-right face
ctx.beginPath()
ctx.move(to: CGPoint(x: 627, y: 437))
ctx.addLine(to: CGPoint(x: 627, y: 520))
ctx.strokePath()

// Rounded pill zipper pull tab
let tabRect = CGRect(x: 601, y: 518, width: 52, height: 72)
let tabPath = CGPath(roundedRect: tabRect, cornerWidth: 18, cornerHeight: 18, transform: nil)
ctx.addPath(tabPath)
ctx.setFillColor(color(0xFCFCFA))
ctx.fillPath()
ctx.addPath(tabPath)
ctx.setStrokeColor(color(0xE85D3F))
ctx.setLineWidth(26)
ctx.strokePath()

// Tiny hole dot inside pull tab
ctx.setFillColor(color(0xE85D3F))
ctx.fillEllipse(in: CGRect(x: 627 - 8, y: 560 - 8, width: 16, height: 16))
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: URL(fileURLWithPath: outputPath))
"""

ICONSET_SIZES = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

def main() -> None:
    OUTPUT_ICNS.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="parcelzip-icon-") as tmp:
        tmp_path = pathlib.Path(tmp)
        swift_file = tmp_path / "render.swift"
        master_png = tmp_path / "master_1024.png"
        iconset_dir = tmp_path / "AppIcon.iconset"
        iconset_dir.mkdir()

        swift_file.write_text(SWIFT_RENDERER, encoding="utf-8")
        subprocess.run(["swift", str(swift_file), str(master_png)], check=True)

        for filename, px in ICONSET_SIZES:
            out_file = iconset_dir / filename
            if px == 1024:
                shutil.copy2(master_png, out_file)
            else:
                subprocess.run(
                    ["sips", "-z", str(px), str(px), str(master_png), "--out", str(out_file)],
                    check=True,
                    stdout=subprocess.DEVNULL,
                )

        subprocess.run(
            ["iconutil", "-c", "icns", str(iconset_dir), "-o", str(OUTPUT_ICNS)],
            check=True,
        )
        print(f"Generated {OUTPUT_ICNS} ({OUTPUT_ICNS.stat().st_size} bytes)")

if __name__ == "__main__":
    main()
