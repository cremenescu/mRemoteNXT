#!/usr/bin/env swift
// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.
//
// Draws the connection icons in App/Resources/Icons. They follow mRemoteNG's set (v1.76.20),
// which ships them at 16 × 16 pixels only: the same colours, letters and pictures, drawn as
// vectors here so every screen gets sharp pixels.
//
// Each icon becomes one TIFF holding 16, 32, 64 and 128 pixel versions of a 16-point image;
// AppKit picks the one that fits the size and the screen it is drawn at. The 16-pixel one is
// mRemoteNG's original from scripts/icons-16px where there is one; the others are drawn here.
// mRemoteNXT's icon, shown for the Icon values mRemote and mRemoteNG, is drawn from the app
// icon in mRemoteNXT.icon.
// Linux and Windows come from the SVGs in scripts/icons-svg, and PuTTY is PuTTY's own icon
// from scripts/icons-putty; their terms are in NOTICE.
//
//     swift scripts/render-icons.swift App/Resources/Icons
//
// The names are the values of the `Icon` attribute in confCons.xml, so they must not change.

import AppKit
import CoreText

/// The repository: this script is in its scripts folder.
let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent()

// MARK: - Colours and shapes

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

/// Fills `path` with a gradient from `from` at the top left to `to` at the bottom right.
/// The context is flipped: y grows downwards, in units of a 16-point icon.
func fillDiagonal(_ ctx: CGContext, _ path: CGPath, _ from: CGColor, _ to: CGColor) {
    let box = path.boundingBox
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [from, to] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: box.minX, y: box.minY),
                           end: CGPoint(x: box.maxX, y: box.maxY), options: [])
    ctx.restoreGState()
}

func fill(_ ctx: CGContext, _ path: CGPath, _ color: CGColor) {
    ctx.addPath(path)
    ctx.setFillColor(color)
    ctx.fillPath()
}

func stroke(_ ctx: CGContext, _ path: CGPath, _ color: CGColor, _ width: CGFloat) {
    ctx.addPath(path)
    ctx.setStrokeColor(color)
    ctx.setLineWidth(width)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.strokePath()
}

let letterFont = NSFont.systemFont(ofSize: 100, weight: .heavy, width: .condensed) as CTFont

/// The outline of `text` in `letterFont`, in font units (y up, baseline at 0).
func outline(_ text: String) -> CGPath {
    let line = CTLineCreateWithAttributedString(
        NSAttributedString(string: text, attributes: [.font: letterFont, .kern: 2]))
    let glyphs = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let count = CTRunGetGlyphCount(run)
        var ids = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(location: 0, length: count), &ids)
        CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
        for (glyph, position) in zip(ids, positions) {
            if let path = CTFontCreatePathForGlyph(letterFont, glyph, nil) {
                glyphs.addPath(path, transform: CGAffineTransform(translationX: position.x,
                                                                  y: position.y))
            }
        }
    }
    return glyphs
}

/// One size for the letters of every icon: the longest label, TNET, fills 14.4 of the 16
/// points, and the others are set at the same size, never narrowed.
let letterScale: CGFloat = 14.4 / outline("TNET").boundingBox.width

/// The outline of `text` at `letterScale`, centred on `center` across, with the band of its
/// capitals centred on it down, so "Fax", "Log" and "Web" sit on the same line as capitals.
/// The context's y axis points down.
func textPath(_ text: String, center: CGPoint, scale: CGFloat = letterScale) -> CGPath {
    let glyphs = outline(text)
    let cap = CTFontGetCapHeight(letterFont)
    let box = glyphs.boundingBox
    var t = CGAffineTransform(translationX: center.x, y: center.y)
    t = t.scaledBy(x: scale, y: -scale)
    t = t.translatedBy(x: -box.midX, y: -cap / 2)
    return glyphs.copy(using: &t)!
}

// MARK: - The icons

typealias Draw = (CGContext) -> Void

/// A square in a diagonal gradient with white letters: most of the set.
func lettered(_ text: String, _ from: UInt32, _ to: UInt32) -> Draw {
    return { ctx in
        let square = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 16, height: 16),
                            cornerWidth: 1.2, cornerHeight: 1.2, transform: nil)
        fillDiagonal(ctx, square, rgb(from), rgb(to))
        // A faint highlight along the top, as the original squares have.
        let gloss = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 16, height: 8),
                           cornerWidth: 1.2, cornerHeight: 1.2, transform: nil)
        fill(ctx, gloss, rgb(0xFFFFFF, 0.07))
        let letters = textPath(text, center: CGPoint(x: 8, y: 8))
        // A soft shadow keeps the letters readable on the light squares.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 0.35), blur: 0.6,
                      color: rgb(0x000000, 0.28))
        fill(ctx, letters, rgb(0xFFFFFF))
        ctx.restoreGState()
    }
}

/// Draws the SVG at `url` into `rect`, in a context whose y axis points down.
func drawSVG(_ ctx: CGContext, _ url: URL, in rect: CGRect) {
    guard let image = NSImage(contentsOf: url) else { fatalError("\(url.path): unreadable") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
               respectFlipped: true, hints: nil)
    NSGraphicsContext.restoreGraphicsState()
}

/// Tux by Larry Ewing, vectorised by Simon Budig and redrawn by Garrett LeSage, from
/// scripts/icons-svg/Tux.svg (Wikimedia Commons). Its terms are in Tux-README there and in
/// NOTICE.
func linux(_ ctx: CGContext) {
    // The drawing is 216 × 256: as tall as the icon, centred across.
    let height: CGFloat = 16, width = height * 216 / 256
    drawSVG(ctx, repository.appendingPathComponent("scripts/icons-svg/Tux.svg"),
            in: CGRect(x: (16 - width) / 2, y: 0, width: width, height: height))
}

/// The XP-era four-colour flag, from scripts/icons-svg/Windows.svg: a flat version from
/// Wikimedia Commons, recoloured to mRemoteNG's 16-pixel picture. Its terms are in NOTICE.
func windows(_ ctx: CGContext) {
    // The drawing is 170 × 150: as wide as the icon, centred down.
    let width: CGFloat = 16, height = width * 150 / 170
    drawSVG(ctx, repository.appendingPathComponent("scripts/icons-svg/Windows.svg"),
            in: CGRect(x: 0, y: (16 - height) / 2, width: width, height: height))
}

/// mRemoteNXT's own icon, drawn from the app icon: its background, and the N, T and X cards
/// from mRemoteNXT.icon/Assets, as Icon Composer stacks them (the first group on top).
func mRemoteNXT(_ ctx: CGContext) {
    let tile = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 16, height: 16),
                      cornerWidth: 3.6, cornerHeight: 3.6, transform: nil)
    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [rgb(0x8A4BFF), rgb(0x2A0F9E)] as CFArray,
                              locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 8, y: 0), end: CGPoint(x: 8, y: 16),
                           options: [])
    ctx.restoreGState()

    let assets = repository.appendingPathComponent("mRemoteNXT.icon/Assets", isDirectory: true)
    // The whole 1024-unit canvas fills the tile, as in the app icon.
    let window = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    let unit = 16 / window.width
    let canvas = CGRect(x: -window.minX * unit, y: -window.minY * unit,
                        width: 1024 * unit, height: 1024 * unit)
    for group in ["n", "t", "x"] {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 0.3), blur: 0.8, color: rgb(0x000000, 0.35))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        for layer in ["card", "letter"] {
            drawSVG(ctx, assets.appendingPathComponent("\(group)-\(layer).svg"), in: canvas)
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}

/// The colours are those of the original squares, top left and bottom right.
let icons: [(String, Draw)] = [
    ("Anti Virus", lettered("AV", 0x22C3C9, 0x00A4AA)),
    ("Backup", lettered("BAK", 0xBC5E5A, 0x9E3530)),
    ("Build Server", lettered("BS", 0x29912F, 0x006E00)),
    ("Database", lettered("DB", 0xCAB964, 0xAB9A3C)),
    ("Domain Controller", lettered("DC", 0x95B079, 0x739054)),
    ("ESX", lettered("ESX", 0x366060, 0x013637)),
    ("Fax", lettered("Fax", 0x858585, 0x616161)),
    ("File Server", lettered("FS", 0xADB9CE, 0x8D9AB0)),
    ("Finance", lettered("Fin", 0xC59DB8, 0xA67C98)),
    ("Firewall", lettered("FW", 0xFF4800, 0xFFA700)),
    ("Linux", linux),
    ("Log", lettered("Log", 0x5B9B8A, 0x307968)),
    ("Mail Server", lettered("MS", 0x8B8B8B, 0x696969)),
    ("Remote Desktop", lettered("RDP", 0x7874B0, 0x534E90)),
    ("Router", lettered("RTR", 0x8CB298, 0x739A7F)),
    ("SSH", lettered("SSH", 0x8DC63C, 0x74AE22)),
    ("SharePoint", lettered("SP", 0xEE682E, 0xD24300)),
    ("Switch", lettered("SW", 0xAEB38E, 0x959A74)),
    ("Tel", lettered("Tel", 0xA6A6A6, 0x868686)),
    ("Telnet", lettered("TNET", 0x4A9CC6, 0x3284AE)),
    ("Terminal Server", lettered("TS", 0x3356E3, 0x0331C5)),
    ("Test Server", lettered("TST", 0x2D5E2F, 0x003500)),
    ("Virtual Machine", lettered("VM", 0xEE922E, 0xD27100)),
    ("Web Server", lettered("Web", 0x1DD18D, 0x00B46B)),
    ("WiFi", lettered("WiFi", 0x7F3FB0, 0x5B1C90)),
    ("Windows", windows),
    ("Workstation", lettered("WKS", 0x2F2F2F, 0x000000)),
    ("mRemoteNXT", mRemoteNXT),
]

// MARK: - Output

func render(_ draw: Draw, pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    let ctx = graphics.cgContext
    ctx.clear(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    // Draw in a 16-unit square with y pointing down, as the shapes above are written.
    let scale = CGFloat(pixels) / 16
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: scale, y: -scale)
    draw(ctx)
    ctx.flush()
    // Every version is the same 16-point image, at a different density.
    rep.size = NSSize(width: 16, height: 16)
    return rep
}

/// The PNG at `url`, which must be `pixels` wide and high, as a version of a 16-point image;
/// nil if there is no such file.
func png(_ url: URL, pixels: Int) -> NSBitmapImageRep? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    guard let rep = NSBitmapImageRep(data: data),
          rep.pixelsWide == pixels, rep.pixelsHigh == pixels else {
        fatalError("\(url.path): not a \(pixels) × \(pixels) pixel image")
    }
    rep.size = NSSize(width: 16, height: 16)
    return rep
}

/// Pictures taken as they are from another project, one PNG per size, `%d` the pixels.
let pictures: [(String, String)] = [
    // PuTTY's own icon, which PuTTY's icons/mkicon.py draws at any size (MIT licence; see
    // NOTICE and scripts/icons-putty/README).
    ("PuTTY", "scripts/icons-putty/putty-%d.png"),
]

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write("usage: swift scripts/render-icons.swift <output folder>\n".data(using: .utf8)!)
    exit(2)
}
let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
let originals = repository.appendingPathComponent("scripts/icons-16px", isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

/// mRemoteNG's own 16-pixel picture, if it has one: drawn pixel by pixel, it reads better at
/// that size than any drawing scaled down to it, so a screen at 1× still shows the original.
func original(_ name: String) -> NSBitmapImageRep? {
    png(originals.appendingPathComponent("\(name).png"), pixels: 16)
}

func write(_ name: String, _ reps: [NSBitmapImageRep]) throws {
    guard let tiff = NSBitmapImageRep.tiffRepresentationOfImageReps(in:
        reps, using: .lzw, factor: 0) else {
        fatalError("could not encode \(name)")
    }
    try tiff.write(to: folder.appendingPathComponent("\(name).tiff"))
    print(name)
}

for (name, draw) in icons {
    let small = original(name) ?? render(draw, pixels: 16)
    try write(name, [small] + [32, 64, 128].map { render(draw, pixels: $0) })
}

for (name, pattern) in pictures {
    let larger = [32, 64, 128].map { pixels -> NSBitmapImageRep in
        let url = repository.appendingPathComponent(String(format: pattern, pixels))
        guard let rep = png(url, pixels: pixels) else { fatalError("\(url.path): missing") }
        return rep
    }
    guard let small = original(name) else { fatalError("\(name): no 16-pixel original") }
    try write(name, [small] + larger)
}
