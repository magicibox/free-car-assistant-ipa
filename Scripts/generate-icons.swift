import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Generates opaque CarAssist app icons directly into the app bundle during
// the Xcode build, so no binary PNGs need to be committed to the repo.
// Usage: swift generate-icons.swift <output-directory>

let outputDirectory = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : FileManager.default.currentDirectoryPath

try? FileManager.default.createDirectory(
    atPath: outputDirectory,
    withIntermediateDirectories: true
)

func makeIcon(size: Int) -> CGImage? {
    let dimension = CGFloat(size)
    guard let context = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return nil }

    // Opaque dark navy / slate background (no alpha channel).
    let topColor = CGColor(red: 0.043, green: 0.071, blue: 0.149, alpha: 1)
    let bottomColor = CGColor(red: 0.118, green: 0.161, blue: 0.231, alpha: 1)
    if let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [topColor, bottomColor] as CFArray,
        locations: [0, 1]
    ) {
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: dimension),
            end: CGPoint(x: 0, y: 0),
            options: []
        )
    } else {
        context.setFillColor(topColor)
        context.fill(CGRect(x: 0, y: 0, width: dimension, height: dimension))
    }

    let cyan = CGColor(red: 0.133, green: 0.827, blue: 0.933, alpha: 1)
    let centerX = dimension * 0.5

    // Subtle soundwave bars either side of the microphone.
    context.setStrokeColor(cyan.copy(alpha: 0.55) ?? cyan)
    context.setLineCap(.round)
    let barHeights: [CGFloat] = [0.10, 0.18, 0.26]
    for (index, heightFraction) in barHeights.enumerated() {
        let offset = dimension * (0.24 + CGFloat(index) * 0.075)
        let barHeight = dimension * heightFraction
        context.setLineWidth(dimension * 0.028)
        for sign in [-1.0, 1.0] {
            let x = centerX + CGFloat(sign) * offset
            context.move(to: CGPoint(x: x, y: dimension * 0.52 - barHeight / 2))
            context.addLine(to: CGPoint(x: x, y: dimension * 0.52 + barHeight / 2))
            context.strokePath()
        }
    }

    // Glowing cyan microphone, centered with generous safe-area padding.
    context.setShadow(
        offset: .zero,
        blur: dimension * 0.045,
        color: cyan.copy(alpha: 0.85)
    )
    context.setFillColor(cyan)
    let micWidth = dimension * 0.20
    let micHeight = dimension * 0.36
    let micRect = CGRect(
        x: centerX - micWidth / 2,
        y: dimension * 0.44,
        width: micWidth,
        height: micHeight
    )
    context.addPath(
        CGPath(
            roundedRect: micRect,
            cornerWidth: micWidth / 2,
            cornerHeight: micWidth / 2,
            transform: nil
        )
    )
    context.fillPath()

    // Microphone cradle arc.
    context.setStrokeColor(cyan)
    context.setLineWidth(dimension * 0.035)
    context.setLineCap(.round)
    context.addArc(
        center: CGPoint(x: centerX, y: dimension * 0.52),
        radius: dimension * 0.185,
        startAngle: .pi,
        endAngle: 0,
        clockwise: false
    )
    context.strokePath()

    // Stem and base.
    context.move(to: CGPoint(x: centerX, y: dimension * 0.335))
    context.addLine(to: CGPoint(x: centerX, y: dimension * 0.24))
    context.strokePath()
    context.move(to: CGPoint(x: centerX - dimension * 0.11, y: dimension * 0.24))
    context.addLine(to: CGPoint(x: centerX + dimension * 0.11, y: dimension * 0.24))
    context.strokePath()

    return context.makeImage()
}

let icons: [(size: Int, filename: String)] = [
    (120, "AppIcon60x60@2x.png"),
    (180, "AppIcon60x60@3x.png"),
    (152, "AppIcon76x76@2x~ipad.png")
]

for icon in icons {
    guard let image = makeIcon(size: icon.size) else {
        FileHandle.standardError.write(Data("Failed to render \(icon.filename)\n".utf8))
        exit(1)
    }
    let url = URL(fileURLWithPath: outputDirectory)
        .appendingPathComponent(icon.filename)
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        FileHandle.standardError.write(Data("Failed to create \(icon.filename)\n".utf8))
        exit(1)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        FileHandle.standardError.write(Data("Failed to write \(icon.filename)\n".utf8))
        exit(1)
    }
    print("Generated \(icon.filename) (\(icon.size)x\(icon.size))")
}
