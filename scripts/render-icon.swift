#!/usr/bin/env swift
// Draws docs/icon.png, the README's icon: the wand.and.stars symbol Dia's Settings shows beside Patches, in white
// on a purple tile with macOS's icon shape. Run from the repo root: swift scripts/render-icon.swift
import AppKit

let px = 512
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
let side = CGFloat(px)

// macOS's icon grid: the tile is 824 of 1024 points, centred, with a soft shadow below it.
let inset = side * 100 / 1024
let tile = CGRect(x: inset, y: inset, width: side - 2 * inset, height: side - 2 * inset)
let layer = CALayer()
layer.frame = tile
layer.cornerRadius = tile.width * 0.225
layer.cornerCurve = .continuous
let shape = CGPath(roundedRect: tile, cornerWidth: layer.cornerRadius, cornerHeight: layer.cornerRadius, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.012), blur: side * 0.03, color: NSColor.black.withAlphaComponent(0.3).cgColor)
ctx.addPath(shape)
ctx.setFillColor(NSColor.black.cgColor)
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(shape)
ctx.clip()
let top = NSColor(srgbRed: 0.56, green: 0.42, blue: 1.0, alpha: 1).cgColor
let bottom = NSColor(srgbRed: 0.33, green: 0.18, blue: 0.86, alpha: 1).cgColor
let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
ctx.restoreGState()

let config = NSImage.SymbolConfiguration(pointSize: tile.width * 0.52, weight: .semibold)
    .applying(.init(paletteColors: [.white]))
let symbol = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)!.withSymbolConfiguration(config)!
let size = symbol.size
symbol.draw(in: CGRect(x: tile.midX - size.width / 2, y: tile.midY - size.height / 2, width: size.width, height: size.height))

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "docs/icon.png"))
print("docs/icon.png")
