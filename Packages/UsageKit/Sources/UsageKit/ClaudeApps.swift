import Foundation
import CoreFoundation

public enum Badge: Codable, Hashable, Sendable {
    case glyph(String)
    case letters(String)

    public var normalized: Badge {
        if case let .letters(value) = self {
            return .letters(value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
        }
        return self
    }
}

public enum ClaudeAppsError: LocalizedError, Sendable {
    case invalidSlug, invalidName, invalidBadge, invalidColor, duplicateProfile, invalidConfig, invalidStore

    public var errorDescription: String? {
        switch self {
        case .invalidSlug: String(localized: "Use 1–24 lowercase letters, numbers or hyphens; start with a letter or number. ‘main’ is reserved.")
        case .invalidName: String(localized: "Enter a name of 1–64 characters without slashes, colons or control characters.")
        case .invalidBadge: String(localized: "Choose a symbol or enter 1–2 letters.")
        case .invalidColor: String(localized: "Choose one of the eight badge colours.")
        case .duplicateProfile: String(localized: "An app with this name or profile ID already exists.")
        case .invalidConfig: String(localized: "The Claude config is empty or invalid. It has not been changed.")
        case .invalidStore: String(localized: "The Claude Apps profile store is invalid. It has not been changed.")
        }
    }
}

public struct ClaudeAppProfile: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var badge: Badge
    public var colorHex: String

    public init(id: String, name: String, badge: Badge, colorHex: String) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.badge = badge.normalized
        self.colorHex = "#" + (colorHex.hasPrefix("#") ? String(colorHex.dropFirst()) : colorHex).uppercased()
    }

    public func validated() throws -> Self {
        guard Self.validSlug(id) else { throw ClaudeAppsError.invalidSlug }
        guard !name.isEmpty, name.count <= 64, name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || "/:".unicodeScalars.contains($0) })
        else { throw ClaudeAppsError.invalidName }
        switch badge {
        case let .glyph(name):
            guard ClaudeAppPalette.glyphs.contains(where: { $0.name == name }) else { throw ClaudeAppsError.invalidBadge }
        case let .letters(value):
            guard (1...2).contains(value.count), badge == badge.normalized,
                  !value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) })
            else { throw ClaudeAppsError.invalidBadge }
        }
        guard ClaudeAppPalette.colors.contains(colorHex) else { throw ClaudeAppsError.invalidColor }
        return self
    }

    public static func validSlug(_ value: String) -> Bool {
        value != "main" && (1...24).contains(value.utf8.count) &&
            value.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 } &&
            value.utf8.first != 45
    }

    public static func slug(from name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        let parts = folded.components(separatedBy: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789").inverted)
        return String(parts.filter { !$0.isEmpty }.joined(separator: "-").prefix(24))
    }
}

public enum ClaudeAppPalette {
    public struct Glyph: Sendable, Identifiable {
        public let name: String
        public let codePoint: UInt32
        public var id: String { name }
        public var character: String { UnicodeScalar(codePoint).map(String.init) ?? "" }
    }

    // Remixicon 4.9.1, fonts/remixicon.css. Badges never use SF Symbols.
    public static let glyphs: [Glyph] = [
        .init(name: "star-fill", codePoint: 0xf186), .init(name: "heart-fill", codePoint: 0xee0e),
        .init(name: "flashlight-fill", codePoint: 0xed3c), .init(name: "leaf-fill", codePoint: 0xeea2),
        .init(name: "fire-fill", codePoint: 0xed32), .init(name: "moon-fill", codePoint: 0xef72),
        .init(name: "sun-fill", codePoint: 0xf1bc), .init(name: "briefcase-fill", codePoint: 0xeaf4),
        .init(name: "home-fill", codePoint: 0xee26), .init(name: "flask-fill", codePoint: 0xed3e),
        .init(name: "graduation-cap-fill", codePoint: 0xf332), .init(name: "code-s-slash-fill", codePoint: 0xebac),
        .init(name: "rocket-fill", codePoint: 0xf095), .init(name: "shield-fill", codePoint: 0xf103),
        .init(name: "user-fill", codePoint: 0xf25f), .init(name: "building-fill", codePoint: 0xeb0e),
        .init(name: "music-fill", codePoint: 0xef84), .init(name: "camera-fill", codePoint: 0xeb2e),
        .init(name: "gamepad-fill", codePoint: 0xedaa), .init(name: "cup-fill", codePoint: 0xec05),
        .init(name: "flag-fill", codePoint: 0xed3a), .init(name: "key-fill", codePoint: 0xee70),
        .init(name: "plant-fill", codePoint: 0xf006), .init(name: "earth-fill", codePoint: 0xec79),
    ]
    public static let colors = ["#FF8A00", "#E5484D", "#D6409F", "#8E4EC6", "#3E63DD", "#0090FF", "#12A594", "#46A758"]
}

public struct ClaudeAppPaths: Sendable {
    public let home: URL
    public init(home: URL) { self.home = home.standardizedFileURL }
    public var applications: URL { home.appendingPathComponent("Applications", isDirectory: true) }
    public var support: URL { home.appendingPathComponent("Library/Application Support", isDirectory: true) }
    public var storage: URL { support.appendingPathComponent("ClaudeUsage", isDirectory: true) }
    public var store: URL { storage.appendingPathComponent("claude-apps.json") }
    public var removed: URL { storage.appendingPathComponent("removed", isDirectory: true) }
    public var mainData: URL { support.appendingPathComponent("Claude", isDirectory: true) }
    public func bundle(_ profile: ClaudeAppProfile) -> URL { applications.appendingPathComponent("Claude (\(profile.name)).app", isDirectory: true) }
    public func data(_ slug: String) -> URL { support.appendingPathComponent("Claude-\(slug)", isDirectory: true) }
    public func stamp(_ slug: String) -> URL { storage.appendingPathComponent("claude-apps/\(slug).json") }
}

public enum ClaudeAppStore {
    public static func validate(_ profiles: [ClaudeAppProfile]) throws {
        var ids = Set<String>()
        var names = Set<String>()
        for profile in profiles {
            _ = try profile.validated()
            guard ids.insert(profile.id).inserted,
                  names.insert(profile.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))).inserted
            else { throw ClaudeAppsError.duplicateProfile }
        }
    }

    public static func read(from url: URL) throws -> [ClaudeAppProfile] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do {
            let profiles = try JSONDecoder().decode([ClaudeAppProfile].self, from: Data(contentsOf: url))
            try validate(profiles)
            return profiles
        } catch { throw ClaudeAppsError.invalidStore }
    }

    public static func write(_ profiles: [ClaudeAppProfile], to url: URL) throws {
        try validate(profiles)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(profiles).write(to: url, options: .atomic)
    }
}

public enum ClaudeDesktopConfig {
    public static func file(in directory: URL) -> URL { directory.appendingPathComponent("claude_desktop_config.json") }

    private static func contents(at url: URL) throws -> (Data?, [String: Any]) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, [:]) }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty, let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["preferences"] == nil || root["preferences"] is [String: Any]
        else { throw ClaudeAppsError.invalidConfig }
        return (data, root)
    }

    public static func menuBarEnabled(in directory: URL) throws -> Bool {
        let (_, root) = try contents(at: file(in: directory))
        guard let value = (root["preferences"] as? [String: Any])?["menuBarEnabled"] else { return true }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { throw ClaudeAppsError.invalidConfig }
        return number.boolValue
    }

    public static func setMenuBarEnabled(_ enabled: Bool, in directory: URL, now: Date = Date(), timeZone: TimeZone = .current) throws {
        let url = file(in: directory)
        let (original, existing) = try contents(at: url)
        var root = existing
        var preferences = root["preferences"] as? [String: Any] ?? [:]
        preferences["menuBarEnabled"] = enabled
        root["preferences"] = preferences
        let updated = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let original {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.dateFormat = "yyyyMMdd"
            let backup = url.appendingPathExtension("bak-\(formatter.string(from: now))")
            if !FileManager.default.fileExists(atPath: backup.path) {
                try original.write(to: backup, options: .withoutOverwriting)
            }
        }
        try updated.write(to: url, options: .atomic)
    }
}

public enum ClaudeProcessArguments {
    /// KERN_PROCARGS2 = native Int32 argc, executable C string, NUL padding,
    /// then exactly argc NUL-terminated strings. Environment strings are ignored.
    public static func parse(_ buffer: Data) -> [String]? {
        let bytes = [UInt8](buffer)
        guard bytes.count > 4 else { return nil }
        let count = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 0, count <= bytes.count - 4 else { return nil }
        var cursor = 4
        guard let executableEnd = bytes[cursor...].firstIndex(of: 0) else { return nil }
        cursor = executableEnd + 1
        while cursor < bytes.count, bytes[cursor] == 0 { cursor += 1 }
        var arguments: [String] = []
        for _ in 0..<count {
            guard cursor < bytes.count, let end = bytes[cursor...].firstIndex(of: 0),
                  let argument = String(bytes: bytes[cursor..<end], encoding: .utf8) else { return nil }
            arguments.append(argument)
            cursor = end + 1
        }
        return arguments
    }

    public static func userDataDirectory(in arguments: [String]) -> String? {
        arguments.first { $0.hasPrefix("--user-data-dir=") }.map { String($0.dropFirst("--user-data-dir=".count)) }
    }

    public static func userDataDirectory(in buffer: Data) -> String? {
        parse(buffer).flatMap { userDataDirectory(in: $0) }
    }
}

public struct ClaudePixelBounds: Equatable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int
}

public enum ClaudeIconCrop {
    /// Coordinates are in the bitmap's row order. Ignore the translucent shadow.
    public static func bounds(rgba: [UInt8], width: Int, height: Int, bytesPerRow: Int? = nil) -> ClaudePixelBounds? {
        guard width > 0, height > 0, width <= Int.max / 4 else { return nil }
        let stride = bytesPerRow ?? width * 4
        guard stride >= width * 4, height <= Int.max / stride, rgba.count >= stride * height else { return nil }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where rgba[y * stride + x * 4 + 3] > 250 {
                minX = min(minX, x); minY = min(minY, y)
                maxX = max(maxX, x); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX else { return nil }
        return ClaudePixelBounds(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}

public enum ClaudeLegacyLauncher {
    /// Extract the switch from osadecompile output, including escaped AppleScript
    /// quotes and shell single/double quotes around paths containing spaces.
    public static func dataDirectory(in script: String) -> String? {
        let unescaped = script.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        guard let range = unescaped.range(of: "--user-data-dir=") else { return nil }
        let tail = unescaped[range.upperBound...]
        let before = unescaped[..<range.lowerBound].last
        let quote: Character? = ["'", "\""].contains(before) ? before : nil
        let value: Substring
        if let quote, let end = tail.firstIndex(of: quote) { value = tail[..<end] }
        else if let first = tail.first, ["'", "\""].contains(first), let end = tail.dropFirst().firstIndex(of: first) {
            value = tail[tail.index(after: tail.startIndex)..<end]
        } else {
            value = tail.prefix { $0 != "\"" && $0 != "'" && $0 != "\n" }
        }
        let path = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }
}

/// Bundle metadata transforms are independent of codesign and the filesystem.
public enum ClaudeAppSigning {
    public static let mainBundleIdentifier = "com.anthropic.claudefordesktop"

    public static func bundleIdentifier(slug: String) -> String {
        "\(mainBundleIdentifier).account.\(slug)"
    }

    public static func filteredEntitlements(_ original: [String: Any]) -> [String: Any] {
        var result = original.filter { key, _ in
            key != "com.apple.application-identifier" && key != "keychain-access-groups" &&
                !key.hasPrefix("com.apple.developer.")
        }
        result["com.apple.security.cs.disable-library-validation"] = true
        return result
    }

    public static func cloneInfo(_ original: [String: Any], name: String, slug: String) -> [String: Any] {
        var result = original
        result["CFBundleIdentifier"] = bundleIdentifier(slug: slug)
        result["CFBundleDisplayName"] = "Claude (\(name))"
        result.removeValue(forKey: "CFBundleURLTypes")
        result.removeValue(forKey: "CFBundleDocumentTypes")
        return result
    }

    public struct Identity: Equatable, Sendable {
        public let sha1: String
        public let name: String
        public var mode: String { "identity:\(sha1.prefix(12))" }
    }

    /// Only accept complete valid-identity lines, never a revoked/expired suffix
    /// or the summary count. Certificate names are not a source of team identity.
    public static func validIdentities(in output: String) -> [Identity] {
        let pattern = #"^\s*\d+\)\s+([A-Fa-f0-9]{40})\s+"([^"]+)"\s*$"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return output.components(separatedBy: .newlines).compactMap { line in
            guard let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let hash = Range(match.range(at: 1), in: line), let name = Range(match.range(at: 2), in: line) else { return nil }
            return Identity(sha1: line[hash].uppercased(), name: String(line[name]))
        }
    }

    public static func isSHA1(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }
}

public struct ClaudeAppStamp: Codable, Sendable {
    public let sourceVersion: String
    public let icnsSHA256: String
    // Optional fields keep stamps from earlier builds readable and migratable.
    public let signedAt: Date?
    public let entitlementsSHA256: String?
    public let signingMode: String?
    public let bundleIdentifier: String?
    public let signatureHash: String?
    public let signingFallback: String?

    public init(sourceVersion: String, icnsSHA256: String, signedAt: Date? = nil, entitlementsSHA256: String? = nil,
                signingMode: String? = nil, bundleIdentifier: String? = nil, signatureHash: String? = nil,
                signingFallback: String? = nil) {
        self.sourceVersion = sourceVersion
        self.icnsSHA256 = icnsSHA256
        self.signedAt = signedAt
        self.entitlementsSHA256 = entitlementsSHA256
        self.signingMode = signingMode
        self.bundleIdentifier = bundleIdentifier
        self.signatureHash = signatureHash
        self.signingFallback = signingFallback
    }

    public func needsSigningMigration(slug: String, signingMode: String) -> Bool {
        bundleIdentifier != ClaudeAppSigning.bundleIdentifier(slug: slug) || self.signingMode != signingMode
    }

    /// Track actual code changes, not refreshes or attempts to display a sheet.
    public var permissionsRevision: String? {
        guard let bundleIdentifier, let signingMode, let signatureHash else { return nil }
        return "\(bundleIdentifier)|\(signingMode)|\(signatureHash)"
    }
}

public enum ClaudeAppSignIn {
    /// Only key presence matters. Token values are never exposed by this helper.
    public static func isSignedIn(config data: Data?) -> Bool {
        guard let data, let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return root.keys.contains("oauth:tokenCacheV2") || root.keys.contains("oauth:tokenCache")
    }
}
