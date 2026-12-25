import AppKit
// 画出 app 图标：swift icon.swift <输出.png>
let size = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let box = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(red: 0.10, green: 0.55, blue: 0.50, alpha: 1), ending: NSColor(red: 0.05, green: 0.33, blue: 0.38, alpha: 1))!.draw(in: box, angle: -90)
let config = NSImage.SymbolConfiguration(pointSize: 430, weight: .medium).applying(.init(paletteColors: [.white]))
let symbol = NSImage(systemSymbolName: "checkmark.arrow.trianglehead.counterclockwise", accessibilityDescription: nil)
    ?? NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)!
let image = symbol.withSymbolConfiguration(config)!
image.draw(in: NSRect(x: (size - image.size.width) / 2, y: (size - image.size.height) / 2, width: image.size.width, height: image.size.height))
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
