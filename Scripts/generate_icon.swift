import Cocoa

guard CommandLine.arguments.count > 1 else {
    fputs("Usage: swift generate_icon.swift <iconset-output-dir> [source-image-path]\n", stderr)
    exit(1)
}

let dir = CommandLine.arguments[1]
let sourcePath = CommandLine.arguments.count > 2
    ? CommandLine.arguments[2]
    : URL(fileURLWithPath: CommandLine.arguments[0])
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Resources/icon-source.jpg").path

guard let sourceImage = NSImage(contentsOfFile: sourcePath),
      let cgSource = sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Error: Could not load source image at \(sourcePath)\n", stderr)
    exit(1)
}

// Render source into deterministic 8-bit RGBA buffer to detect non-black artwork bounds.
let srcW = cgSource.width
let srcH = cgSource.height
var rgba = [UInt8](repeating: 0, count: srcW * srcH * 4)
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let scanCtx = CGContext(
    data: &rgba,
    width: srcW,
    height: srcH,
    bitsPerComponent: 8,
    bytesPerRow: srcW * 4,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("Error: Could not allocate CGContext for scanning\n", stderr)
    exit(1)
}
scanCtx.draw(cgSource, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))

var minX = srcW
var minY = srcH
var maxX = 0
var maxY = 0
let threshold: UInt8 = 18

for y in 0..<srcH {
    let rowOffset = y * srcW * 4
    for x in 0..<srcW {
        let idx = rowOffset + x * 4
        if rgba[idx] > threshold || rgba[idx + 1] > threshold || rgba[idx + 2] > threshold {
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
        }
    }
}

let cropRect: CGRect
if maxX > minX && maxY > minY {
    let pad = 4
    let cx = max(0, minX - pad)
    let cy = max(0, minY - pad)
    let cw = min(srcW - cx, (maxX - minX + 1) + pad * 2)
    let ch = min(srcH - cy, (maxY - minY + 1) + pad * 2)
    cropRect = CGRect(x: cx, y: cy, width: cw, height: ch)
} else {
    cropRect = CGRect(x: 0, y: 0, width: srcW, height: srcH)
}

guard let croppedCG = cgSource.cropping(to: cropRect) else {
    fputs("Error: Could not crop source CGImage\n", stderr)
    exit(1)
}
let croppedNS = NSImage(cgImage: croppedCG, size: NSSize(width: croppedCG.width, height: croppedCG.height))

try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = size * scale
        let p = CGFloat(px)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { continue }
        rep.size = NSSize(width: px, height: px)

        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            continue
        }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high

        // Clear transparent canvas
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: p, height: p).fill()

        // macOS HIG squircle box
        let boxRect = NSRect(x: p * 0.08, y: p * 0.08, width: p * 0.84, height: p * 0.84)
        let box = NSBezierPath(roundedRect: boxRect, xRadius: p * 0.21, yRadius: p * 0.21)

        NSGraphicsContext.saveGraphicsState()
        box.addClip()

        // Pure black backdrop matching the suit
        NSColor.black.setFill()
        boxRect.fill()

        // Fit artwork nicely inside ~78% of the squircle with optical vertical centering
        let artMaxW = boxRect.width * 0.78
        let artMaxH = boxRect.height * 0.80
        let aspect = CGFloat(croppedCG.width) / CGFloat(max(1, croppedCG.height))
        var drawW = artMaxH * aspect
        var drawH = artMaxH
        if drawW > artMaxW {
            drawW = artMaxW
            drawH = drawW / aspect
        }
        let drawX = boxRect.midX - drawW / 2
        let drawY = boxRect.midY - drawH / 2 - p * 0.01
        croppedNS.draw(
            in: NSRect(x: drawX, y: drawY, width: drawW, height: drawH),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        // Subtle dark-glass rim stroke so the black squircle reads crisply on dark Dock/Finder
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14).setStroke()
        box.lineWidth = max(1.0, p * 0.012)
        box.stroke()

        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        if let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
    }
}
