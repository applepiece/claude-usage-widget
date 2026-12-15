import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers
import UsageKit

struct ClaudeAppFailure: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// No NSApplication, window, icon cache, or source-bundle writes. The same renderer
/// serves CLI PNG output, the live preview, and the installer's iconset.
enum ClaudeAppIcon {
    static let sourceIcon = URL(fileURLWithPath: "/Applications/Claude.app/Contents/Resources/electron.icns")

    static func registerFont() throws {
        guard let url = Bundle.main.url(forResource: "remixicon", withExtension: "ttf", subdirectory: "Fonts") else {
            throw ClaudeAppFailure(String(localized: "The bundled Remixicon font is missing."))
        }
        // Repeated registration is harmless; CoreText returns alreadyRegistered.
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }

    @MainActor static func chromeImage(_ character: String, size: CGFloat = 18) -> NSImage {
        try? registerFont()
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let font = NSFont(name: "remixicon", size: size) ?? .systemFont(ofSize: size)
            let text = NSAttributedString(string: character, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
            let bounds = text.size()
            text.draw(at: NSPoint(x: rect.midX - bounds.width / 2, y: rect.midY - bounds.height / 2))
            return true
        }
        image.isTemplate = true
        return image
    }

    static func color(_ hex: String) -> CGColor {
        let value = UInt32(hex.replacingOccurrences(of: "#", with: ""), radix: 16) ?? 0
        let components = [CGFloat((value >> 16) & 255) / 255, CGFloat((value >> 8) & 255) / 255,
                          CGFloat(value & 255) / 255, CGFloat(1)]
        return CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: components)!
    }

    private static func context(size: Int) throws -> CGContext {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: size * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw ClaudeAppFailure(String(localized: "Could not create the app icon bitmap.")) }
        context.interpolationQuality = .high
        return context
    }

    static func largestImage(at url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = (0..<CGImageSourceGetCount(source)).compactMap({ CGImageSourceCreateImageAtIndex(source, $0, nil) })
                .max(by: { $0.width * $0.height < $1.width * $1.height }) else {
            throw ClaudeAppFailure(String(localized: "Could not read Claude’s original app icon."))
        }
        return image
    }

    /// QA uses an in-memory base and never opens a real Claude bundle or profile.
    static func sampleBase() throws -> CGImage {
        let canvas = try context(size: 1024)
        canvas.setFillColor(color("#CC7357"))
        canvas.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
        canvas.setStrokeColor(CGColor(gray: 0.15, alpha: 1))
        canvas.setLineWidth(30)
        for index in 0..<12 {
            let angle = CGFloat(index) * .pi / 6
            canvas.move(to: CGPoint(x: 460 + cos(angle) * 70, y: 530 + sin(angle) * 70))
            canvas.addLine(to: CGPoint(x: 460 + cos(angle) * 235, y: 530 + sin(angle) * 235))
            canvas.strokePath()
        }
        guard let image = canvas.makeImage() else { throw ClaudeAppFailure(String(localized: "Could not create the app icon bitmap.")) }
        return image
    }

    static func render(badge: Badge, colorHex: String, isQA: Bool = false) throws -> CGImage {
        _ = try ClaudeAppProfile(id: "preview", name: "Preview", badge: badge, colorHex: colorHex).validated()
        let original = try isQA ? sampleBase() : largestImage(at: sourceIcon)
        let size = max(original.width, original.height)
        let source = try context(size: size)
        source.draw(original, in: CGRect(x: 0, y: 0, width: original.width, height: original.height))
        guard let bytes = source.data, let sourceImage = source.makeImage(),
              let box = ClaudeIconCrop.bounds(rgba: Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: size * size * 4)),
                                             width: size, height: size),
              let cropped = sourceImage.cropping(to: CGRect(x: box.x, y: box.y, width: box.width, height: box.height))
        else { throw ClaudeAppFailure(String(localized: "Claude’s app icon has no opaque artwork.")) }
        let sampleX = min(box.x + box.width - 1, box.x + max(0, Int(Double(box.width) * 0.04)))
        let sampleY = box.y + box.height / 2
        let offset = (sampleY * size + sampleX) * 4
        let rgba = bytes.assumingMemoryBound(to: UInt8.self)
        let alpha = max(CGFloat(rgba[offset + 3]), 1)
        let canvas = try context(size: 1024)
        let sampled = [CGFloat(rgba[offset]) / alpha, CGFloat(rgba[offset + 1]) / alpha,
                       CGFloat(rgba[offset + 2]) / alpha, CGFloat(1)]
        canvas.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: sampled)!)
        canvas.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
        canvas.draw(cropped, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
        let circle = CGRect(x: 544, y: 120, width: 360, height: 360)
        canvas.setFillColor(CGColor(gray: 1, alpha: 1))
        canvas.fillEllipse(in: circle.insetBy(dx: -16, dy: -16))
        canvas.setFillColor(color(colorHex))
        canvas.fillEllipse(in: circle)

        let text: String
        let font: CTFont
        switch badge.normalized {
        case let .glyph(name):
            try registerFont()
            guard let glyph = ClaudeAppPalette.glyphs.first(where: { $0.name == name }) else { throw ClaudeAppsError.invalidBadge }
            text = glyph.character
            font = CTFontCreateWithName("remixicon" as CFString, 190, nil)
            guard (CTFontCopyPostScriptName(font) as String).lowercased().contains("remix") else {
                throw ClaudeAppFailure(String(localized: "The bundled Remixicon font is missing."))
            }
        case let .letters(value):
            text = value
            let system = NSFont.systemFont(ofSize: value.count == 1 ? 190 : 164, weight: .bold)
            font = NSFont(descriptor: system.fontDescriptor.withDesign(.rounded) ?? system.fontDescriptor,
                          size: system.pointSize) ?? system
        }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        canvas.textPosition = CGPoint(x: circle.midX - bounds.midX, y: circle.midY - bounds.midY)
        CTLineDraw(line, canvas)
        guard let image = canvas.makeImage() else { throw ClaudeAppFailure(String(localized: "Could not create the app icon bitmap.")) }
        return image
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        func isOriginal(_ path: String) -> Bool {
            path == "/Applications/Claude.app" || path.hasPrefix("/Applications/Claude.app/")
        }
        guard !isOriginal(url.standardizedFileURL.path), !isOriginal(url.resolvingSymlinksInPath().path) else {
            throw ClaudeAppFailure(String(localized: "The original Claude app cannot be modified."))
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ClaudeAppFailure(String(localized: "Could not write the app icon PNG."))
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ClaudeAppFailure(String(localized: "Could not write the app icon PNG.")) }
    }

    static func icns(badge: Badge, colorHex: String, isQA: Bool = false) throws -> Data {
        let image = try render(badge: badge, colorHex: colorHex, isQA: isQA)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("claude-app-icon-\(UUID().uuidString)", isDirectory: true)
        let iconset = work.appendingPathComponent("Claude.iconset", isDirectory: true)
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = size * scale
                let canvas = try context(size: pixels)
                canvas.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
                guard let resized = canvas.makeImage() else { throw ClaudeAppFailure(String(localized: "Could not create the app icon bitmap.")) }
                try writePNG(resized, to: iconset.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
            }
        }
        let output = work.appendingPathComponent("electron.icns")
        _ = try ClaudeAppCommand.run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", output.path])
        // Keep temporary render artifacts for diagnosis; no recursive deletion.
        return try Data(contentsOf: output)
    }
}

/// Arguments are never passed through a shell. Read the pipe before waitUntilExit
/// so osadecompile and diagnostic output cannot fill it and deadlock the process.
enum ClaudeAppCommand {
    static func run(_ executable: String, _ arguments: [String], includeStandardError: Bool = true) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = includeStandardError ? pipe : FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ClaudeAppFailure(String(localized: "The command \(URL(fileURLWithPath: executable).lastPathComponent) failed (\(process.terminationStatus))."))
        }
        return String(decoding: data, as: UTF8.self)
    }
}
