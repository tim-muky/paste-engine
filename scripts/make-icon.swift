#!/usr/bin/env swift
// Generates Resources/AppIcon.icns (and docs/icon-preview.png) for Paste Engine.
//
//   swift scripts/make-icon.swift            (run from the project root)
//
// Design: macOS icon grid — 824×824 continuous-corner squircle (radius 185) centered on a 1024 canvas,
// deep indigo → violet → magenta diagonal gradient, soft top sheen, subtle inner shading and rim,
// drop shadow inside the 100 px margin. Glyph: two stacked rounded cards (back one ~55 % white) with a
// crisp four-point sparkle cut into the front card. Every size is rendered from vectors (no downscaling),
// so 16 px stays sharp. Geometry matches `BrandMark` in Sources/PasteEngine/DesignSystem/BrandMark.swift.

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Paths

let fileManager = FileManager.default
let projectRoot: URL = {
    let cwd = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
    if fileManager.fileExists(atPath: cwd.appendingPathComponent("Package.swift").path) { return cwd }
    // Fall back to the script's own location (scripts/ → project root).
    return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
}()
let icnsURL = projectRoot.appendingPathComponent("Resources/AppIcon.icns")
let previewURL = projectRoot.appendingPathComponent("docs/icon-preview.png")

// MARK: - Palette

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
let bodyColors = [rgb(0x3B3BDB), rgb(0x6D4AFF), rgb(0xB04BEA)]
let bodyLocations: [CGFloat] = [0, 0.52, 1]
let sparkleColors = [rgb(0x4338E0), rgb(0x7A45F5), rgb(0xB443E6)]

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: locations)!
}

// MARK: - Shapes (top-left origin, 1024-unit design space)

let canvas: CGFloat = 1024
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyRadius: CGFloat = 185

/// Apple's continuous ("squircle") rounded rect, taken from SwiftUI so it matches system shapes exactly.
func continuousRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

/// Four-point star with concave sides (same construction as `BrandSparkle`).
func sparklePath(center c: CGPoint, radius r: CGFloat, waist k: CGFloat = 0.2) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: c.x, y: c.y - r))
    p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + r * k, y: c.y - r * k))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x + r * k, y: c.y + r * k))
    p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - r * k, y: c.y + r * k))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x - r * k, y: c.y - r * k))
    p.closeSubpath()
    return p
}

// Glyph geometry in units of the body (shared with BrandMark).
let cardSide = body.width * 0.50
let cardRadius = cardSide * 0.24
let backCenter = CGPoint(x: body.minX + body.width * 0.44, y: body.minY + body.height * 0.44)
let frontCenter = CGPoint(x: body.minX + body.width * 0.56, y: body.minY + body.height * 0.56)

func cardRect(_ center: CGPoint) -> CGRect {
    CGRect(x: center.x - cardSide / 2, y: center.y - cardSide / 2, width: cardSide, height: cardSide)
}

// MARK: - Drawing

/// Draws the icon into a `pixels`×`pixels` bitmap.
func renderIcon(pixels: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(pixels) / canvas           // design units → pixels
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    // Top-left origin in design units. Shadow offsets/blur are in device space → scale by `s`, flip y.
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: s, y: -s)

    func shadow(y: CGFloat, blur: CGFloat, alpha: CGFloat, color: UInt32 = 0x000000) {
        ctx.setShadow(offset: CGSize(width: 0, height: -y * s), blur: blur * s, color: rgb(color, alpha))
    }

    let bodyPath = continuousRect(body, radius: bodyRadius)

    // 1 · Drop shadow (ambient + key), kept inside the grid's 100 px margin.
    ctx.saveGState()
    shadow(y: 4, blur: 8, alpha: 0.16)
    ctx.addPath(bodyPath); ctx.setFillColor(rgb(0x2A1F7A)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    shadow(y: 12, blur: 26, alpha: 0.26, color: 0x1A1050)
    ctx.addPath(bodyPath); ctx.setFillColor(rgb(0x2A1F7A)); ctx.fillPath()
    ctx.restoreGState()

    // 2 · Body gradient (diagonal indigo → violet → magenta).
    ctx.saveGState()
    ctx.addPath(bodyPath); ctx.clip()
    ctx.drawLinearGradient(gradient(bodyColors, bodyLocations),
                           start: CGPoint(x: body.minX, y: body.minY),
                           end: CGPoint(x: body.maxX, y: body.maxY), options: [])
    // Depth: a cool glow from the top-left and a warm bloom at the bottom-right.
    ctx.drawRadialGradient(gradient([rgb(0x7A7CFF, 0.30), rgb(0x7A7CFF, 0)], [0, 1]),
                           startCenter: CGPoint(x: 280, y: 200), startRadius: 0,
                           endCenter: CGPoint(x: 280, y: 200), endRadius: 560, options: [])
    ctx.drawRadialGradient(gradient([rgb(0xE05BD8, 0.35), rgb(0xE05BD8, 0)], [0, 1]),
                           startCenter: CGPoint(x: 860, y: 880), startRadius: 0,
                           endCenter: CGPoint(x: 860, y: 880), endRadius: 480, options: [])
    // 3 · Soft top sheen.
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.16), rgb(0xFFFFFF, 0)], [0, 1]),
                           start: CGPoint(x: 0, y: body.minY), end: CGPoint(x: 0, y: body.minY + 380), options: [])
    // 4 · Subtle inner shading toward the bottom edge.
    ctx.drawLinearGradient(gradient([rgb(0x10063A, 0), rgb(0x10063A, 0.22)], [0, 1]),
                           start: CGPoint(x: 0, y: body.maxY - 300), end: CGPoint(x: 0, y: body.maxY), options: [])
    ctx.restoreGState()

    // 5 · Glyph — back card: frosted white (≈ 55 %), slightly brighter at the top, with a faint rim.
    let back = cardRect(backCenter)
    let backPath = continuousRect(back, radius: cardRadius)
    ctx.saveGState()
    ctx.addPath(backPath); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.62), rgb(0xFFFFFF, 0.48)], [0, 1]),
                           start: CGPoint(x: 0, y: back.minY), end: CGPoint(x: 0, y: back.maxY), options: [])
    ctx.addPath(continuousRect(back.insetBy(dx: 1.5, dy: 1.5), radius: cardRadius - 1.5))
    ctx.setLineWidth(3)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.35))
    ctx.strokePath()
    ctx.restoreGState()

    // Front card with a soft contact shadow onto the back card.
    let frontPath = continuousRect(cardRect(frontCenter), radius: cardRadius)
    ctx.saveGState()
    shadow(y: 10, blur: 28, alpha: 0.30, color: 0x1B0F5C)
    ctx.addPath(frontPath)
    ctx.setFillColor(rgb(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()
    // Faint vertical shading on the front card so it reads as a surface, not a hole.
    ctx.saveGState()
    ctx.addPath(frontPath); ctx.clip()
    let front = cardRect(frontCenter)
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0), rgb(0xE9E4FF, 0.55)], [0, 1]),
                           start: CGPoint(x: 0, y: front.minY), end: CGPoint(x: 0, y: front.maxY), options: [])
    ctx.restoreGState()

    // 6 · Sparkle on the front card, filled with the brand gradient.
    let sparkleRadius = cardSide * 0.58 / 2
    let sparkle = sparklePath(center: frontCenter, radius: sparkleRadius)
    ctx.saveGState()
    ctx.addPath(sparkle); ctx.clip()
    ctx.drawLinearGradient(gradient(sparkleColors, [0, 0.5, 1]),
                           start: CGPoint(x: frontCenter.x - sparkleRadius, y: frontCenter.y - sparkleRadius),
                           end: CGPoint(x: frontCenter.x + sparkleRadius, y: frontCenter.y + sparkleRadius), options: [])
    ctx.restoreGState()

    // 6b · Small white accent sparkle in the free top-trailing corner (drops out below 128 px).
    if pixels >= 128 {
        ctx.saveGState()
        shadow(y: 4, blur: 14, alpha: 0.22, color: 0x1B0F5C)
        ctx.addPath(sparklePath(center: CGPoint(x: 772, y: 258), radius: 46, waist: 0.18))
        ctx.setFillColor(rgb(0xFFFFFF, 0.96))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // 7 · Rim light: thin inner stroke, bright at the top, fading toward the bottom.
    ctx.saveGState()
    ctx.addPath(bodyPath); ctx.clip()
    ctx.addPath(continuousRect(body.insetBy(dx: 1.5, dy: 1.5), radius: bodyRadius - 1.5))
    ctx.setLineWidth(3)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.45), rgb(0xFFFFFF, 0.06), rgb(0xFFFFFF, 0.14)], [0, 0.6, 1]),
                           start: CGPoint(x: 0, y: body.minY), end: CGPoint(x: 0, y: body.maxY), options: [])
    ctx.restoreGState()

    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL, dpi: Int = 72) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "make-icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot create \(url.path)"])
    }
    let props: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "make-icon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Cannot write \(url.path)"])
    }
}

// MARK: - Main

do {
    let iconset = fileManager.temporaryDirectory
        .appendingPathComponent("PasteEngine-\(UUID().uuidString).iconset", isDirectory: true)
    try fileManager.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: iconset) }

    for points in [16, 32, 128, 256, 512] {
        try writePNG(renderIcon(pixels: points), to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
        try writePNG(renderIcon(pixels: points * 2), to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"),
                     dpi: 144)
    }

    try fileManager.createDirectory(at: icnsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", icnsURL.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else {
        throw NSError(domain: "make-icon", code: Int(iconutil.terminationStatus),
                      userInfo: [NSLocalizedDescriptionKey: "iconutil failed (\(iconutil.terminationStatus))"])
    }

    try fileManager.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writePNG(renderIcon(pixels: 1024), to: previewURL, dpi: 144)

    print("✓ \(icnsURL.path)")
    print("✓ \(previewURL.path)")
} catch {
    FileHandle.standardError.write(Data("✗ make-icon: \(error.localizedDescription)\n".utf8))
    exit(1)
}
