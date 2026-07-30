import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate_icon.swift OUTPUT.png\n", stderr)
    exit(2)
}

let canvas = NSSize(width: 1024, height: 1024)
let image = NSImage(size: canvas)
image.lockFocus()

let backgroundRect = NSRect(x: 72, y: 72, width: 880, height: 880)
let background = NSBezierPath(
    roundedRect: backgroundRect,
    xRadius: 210,
    yRadius: 210
)
let backgroundGradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.055, green: 0.075, blue: 0.10, alpha: 1),
    NSColor(calibratedRed: 0.015, green: 0.025, blue: 0.04, alpha: 1),
])
backgroundGradient?.draw(in: background, angle: -45)

NSColor.white.withAlphaComponent(0.22).setStroke()
background.lineWidth = 9
background.stroke()

let markColor = NSColor(calibratedWhite: 0.96, alpha: 1)
markColor.setStroke()
markColor.setFill()

let center = NSPoint(x: 512, y: 625)
let outerDiamond = NSBezierPath()
outerDiamond.move(to: NSPoint(x: center.x, y: center.y + 112))
outerDiamond.line(to: NSPoint(x: center.x + 112, y: center.y))
outerDiamond.line(to: NSPoint(x: center.x, y: center.y - 112))
outerDiamond.line(to: NSPoint(x: center.x - 112, y: center.y))
outerDiamond.close()
outerDiamond.lineWidth = 38
outerDiamond.lineJoinStyle = .round
outerDiamond.stroke()

let innerDiamond = NSBezierPath()
innerDiamond.move(to: NSPoint(x: center.x, y: center.y + 43))
innerDiamond.line(to: NSPoint(x: center.x + 43, y: center.y))
innerDiamond.line(to: NSPoint(x: center.x, y: center.y - 43))
innerDiamond.line(to: NSPoint(x: center.x - 43, y: center.y))
innerDiamond.close()
innerDiamond.fill()

let capsuleRect = NSRect(x: 246, y: 255, width: 532, height: 174)
let capsule = NSBezierPath(
    roundedRect: capsuleRect,
    xRadius: capsuleRect.height / 2,
    yRadius: capsuleRect.height / 2
)
capsule.lineWidth = 42
capsule.stroke()

let progressRect = NSRect(x: 314, y: 316, width: 220, height: 52)
NSBezierPath(
    roundedRect: progressRect,
    xRadius: progressRect.height / 2,
    yRadius: progressRect.height / 2
).fill()

image.unlockFocus()

guard
    let tiff = image.tiffRepresentation,
    let bitmap = NSBitmapImageRep(data: tiff),
    let png = bitmap.representation(using: .png, properties: [:])
else {
    fputs("Unable to render icon\n", stderr)
    exit(1)
}

try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
