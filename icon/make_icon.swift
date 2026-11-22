// Draws the MDViewer app icon (a black fountain pen on white) to icon/AppIcon.png.
// Usage: swift icon/make_icon.swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func gray(_ v: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(gray: v, alpha: a) }

// MARK: Background — standard macOS icon tile (824pt rounded square, 100pt margin)

let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: gray(0, 0.3))
ctx.addPath(tilePath)
ctx.setFillColor(gray(1))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()
let bg = CGGradient(colorsSpace: nil, colors: [gray(1), gray(0.9)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
ctx.restoreGState()

// MARK: Ink stroke left by the nib

let center = CGPoint(x: 545, y: 555)
let angle = -CGFloat.pi / 4
let tipLocal = CGPoint(x: 0, y: -350)
let tip = CGPoint(x: center.x + tipLocal.x * cos(angle) - tipLocal.y * sin(angle),
                  y: center.y + tipLocal.x * sin(angle) + tipLocal.y * cos(angle))

let ink = CGMutablePath()
ink.move(to: tip)
ink.addCurve(to: CGPoint(x: 520, y: 235),
             control1: CGPoint(x: tip.x + 70, y: tip.y - 110),
             control2: CGPoint(x: 420, y: 330))
ink.addCurve(to: CGPoint(x: 760, y: 250),
             control1: CGPoint(x: 600, y: 160),
             control2: CGPoint(x: 680, y: 190))
ctx.addPath(ink)
ctx.setStrokeColor(gray(0))
ctx.setLineWidth(16)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.strokePath()

// MARK: Pen — drawn pointing down around the origin, then rotated 45°

ctx.saveGState()
ctx.translateBy(x: center.x, y: center.y)
ctx.rotate(by: angle)
ctx.setFillColor(gray(0))

// Nib
let nib = CGMutablePath()
nib.move(to: tipLocal)
nib.addQuadCurve(to: CGPoint(x: 74, y: -140), control: CGPoint(x: 66, y: -270))
nib.addLine(to: CGPoint(x: 62, y: -62))
nib.addLine(to: CGPoint(x: -62, y: -62))
nib.addLine(to: CGPoint(x: -74, y: -140))
nib.addQuadCurve(to: tipLocal, control: CGPoint(x: -66, y: -270))
nib.closeSubpath()
ctx.addPath(nib)
ctx.fillPath()

// Grip section and barrel
ctx.addPath(CGPath(roundedRect: CGRect(x: -60, y: -50, width: 120, height: 92),
                   cornerWidth: 10, cornerHeight: 10, transform: nil))
ctx.fillPath()
// Barrel: squared-off bottom, domed top
let barrel = CGMutablePath()
barrel.move(to: CGPoint(x: -76, y: 66))
barrel.addArc(tangent1End: CGPoint(x: -76, y: 54), tangent2End: CGPoint(x: 0, y: 54), radius: 12)
barrel.addArc(tangent1End: CGPoint(x: 76, y: 54), tangent2End: CGPoint(x: 76, y: 100), radius: 12)
barrel.addLine(to: CGPoint(x: 76, y: 320))
barrel.addCurve(to: CGPoint(x: -76, y: 320),
                control1: CGPoint(x: 76, y: 405), control2: CGPoint(x: -76, y: 405))
barrel.closeSubpath()
ctx.addPath(barrel)
ctx.fillPath()

// White details: slit, breather hole, cap band, clip
ctx.setStrokeColor(gray(1))
ctx.setLineCap(.round)
ctx.setLineWidth(8)
ctx.move(to: CGPoint(x: 0, y: -330))
ctx.addLine(to: CGPoint(x: 0, y: -180))
ctx.strokePath()

ctx.setFillColor(gray(1))
ctx.fillEllipse(in: CGRect(x: -17, y: -177, width: 34, height: 34))

ctx.setLineWidth(9)
ctx.setLineCap(.butt)
ctx.move(to: CGPoint(x: -76, y: 112))
ctx.addLine(to: CGPoint(x: 76, y: 112))
ctx.strokePath()

ctx.setLineWidth(7)
ctx.addPath(CGPath(roundedRect: CGRect(x: 18, y: 150, width: 30, height: 200),
                   cornerWidth: 15, cornerHeight: 15, transform: nil))
ctx.strokePath()

// Subtle gloss on the barrel
ctx.setFillColor(gray(1, 0.18))
ctx.addPath(CGPath(roundedRect: CGRect(x: -54, y: 130, width: 16, height: 220),
                   cornerWidth: 8, cornerHeight: 8, transform: nil))
ctx.fillPath()
ctx.restoreGState()

// MARK: Write PNG

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1
              ? CommandLine.arguments[1]
              : "\(#filePath)/../AppIcon.png").standardizedFileURL
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print("Wrote \(out.path)")
