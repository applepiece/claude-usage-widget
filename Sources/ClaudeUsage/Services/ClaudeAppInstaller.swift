import AppKit
import CryptoKit
import Darwin
import UsageKit
import os

struct ClaudeLegacyApp: Identifiable, Codable, Sendable {
    var id: String { bundlePath }
    let name: String
    let bundlePath: String
    let dataDirectory: String?
    let slug: String?
    let error: String?
}

enum ClaudeAppInstallStep: Int, CaseIterable, Sendable {
    case copying, applyingIcon, signing, registering

    var title: String {
        switch self {
        case .copying: String(localized: "Copying Claude")
        case .applyingIcon: String(localized: "Applying icon")
        case .signing: String(localized: "Signing")
        case .registering: String(localized: "Registering")
        }
    }
}

enum ClaudeAppSignature: String, Sendable {
    case adhocOK = "adhoc-ok", identityOK = "identity-ok", broken, missing

    var isValid: Bool { self == .adhocOK || self == .identityOK }
}

struct ClaudeRemovedApp: Identifiable, Sendable {
    var id: URL { url }
    let url: URL
    let bytes: Int64
}

/// All paths are explicit. QA never calls this disk layer. Only the outer
/// bundle is re-signed; nested helpers and frameworks keep their signatures.
struct ClaudeAppDisk: Sendable {
    let paths: ClaudeAppPaths
    static let source = URL(fileURLWithPath: "/Applications/Claude.app", isDirectory: true)
    static let bundleID = ClaudeAppSigning.mainBundleIdentifier
    private var files: FileManager { .default }

    func version(at bundle: URL) -> String {
        (try? info(at: bundle)["CFBundleShortVersionString"] as? String) ?? "—"
    }

    func info(at bundle: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw ClaudeAppFailure(String(localized: "Claude’s Info.plist is invalid."))
        }
        return info
    }

    func requireSource() throws -> String {
        guard files.fileExists(atPath: Self.source.path),
              try info(at: Self.source)["CFBundleIdentifier"] as? String == Self.bundleID else {
            throw ClaudeAppFailure(String(localized: "Install the official Claude app in /Applications first."))
        }
        return version(at: Self.source)
    }

    /// Refuse symlinks anywhere on a destination path. In particular, a symlinked
    /// clone or resource must never redirect writes into the signed original.
    func requireSafe(_ url: URL) throws {
        var component = url.standardizedFileURL
        guard component.path.hasPrefix(paths.home.path + "/"), component != Self.source else {
            throw ClaudeAppFailure(String(localized: "This app path is outside the managed folders."))
        }
        while component.path != "/" {
            if let attributes = try? files.attributesOfItem(atPath: component.path),
               attributes[.type] as? FileAttributeType == .typeSymbolicLink {
                throw ClaudeAppFailure(String(localized: "A managed app path is a symbolic link. No files were changed."))
            }
            component.deleteLastPathComponent()
        }
    }

    func sameFile(_ first: URL, _ second: URL) throws -> Bool {
        let lhs = try files.attributesOfItem(atPath: first.path)
        let rhs = try files.attributesOfItem(atPath: second.path)
        guard let leftDevice = lhs[.systemNumber] as? NSNumber, let rightDevice = rhs[.systemNumber] as? NSNumber,
              let leftFile = lhs[.systemFileNumber] as? NSNumber, let rightFile = rhs[.systemFileNumber] as? NSNumber else { return false }
        return leftDevice == rightDevice && leftFile == rightFile
    }

    func archive(_ url: URL, name: String) throws -> URL {
        try requireSafe(url)
        try requireSafe(paths.removed)
        try files.createDirectory(at: paths.removed, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let isBundle = url.pathExtension == "app" || url.lastPathComponent.contains(".app.tmp-")
        let ext = isBundle ? ".app" : (url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)")
        let base = "\(name)-\(formatter.string(from: Date()))"
        var target = paths.removed.appendingPathComponent(base + ext)
        if files.fileExists(atPath: target.path) { target = paths.removed.appendingPathComponent(base + "-\(UUID().uuidString)" + ext) }
        try files.moveItem(at: url, to: target)
        return target
    }

    func legacyApps() throws -> [ClaudeLegacyApp] {
        guard files.fileExists(atPath: paths.applications.path) else { return [] }
        let bundles = try files.contentsOfDirectory(at: paths.applications, includingPropertiesForKeys: nil)
        return bundles.filter {
            $0.lastPathComponent.hasPrefix("Claude (") && $0.lastPathComponent.hasSuffix(").app") &&
                files.fileExists(atPath: $0.appendingPathComponent("Contents/MacOS/applet").path)
        }.sorted { $0.path < $1.path }.map { bundle in
            let name = String(bundle.lastPathComponent.dropFirst("Claude (".count).dropLast(").app".count))
            do {
                try requireSafe(bundle)
                let script = try ClaudeAppCommand.run("/usr/bin/osadecompile", [bundle.appendingPathComponent("Contents/Resources/Scripts/main.scpt").path])
                guard let raw = ClaudeLegacyLauncher.dataDirectory(in: script) else {
                    throw ClaudeAppFailure(String(localized: "The old launcher has no readable profile directory."))
                }
                let expanded = (raw as NSString).expandingTildeInPath
                let directory = URL(fileURLWithPath: expanded).standardizedFileURL
                let suffix = directory.lastPathComponent
                guard suffix.hasPrefix("Claude-"), ClaudeAppProfile.validSlug(String(suffix.dropFirst("Claude-".count))),
                      directory == paths.data(String(suffix.dropFirst("Claude-".count))) else {
                    throw ClaudeAppFailure(String(localized: "The old launcher uses a nonstandard profile directory. Conversion was not attempted."))
                }
                return ClaudeLegacyApp(name: name, bundlePath: bundle.path, dataDirectory: directory.path,
                                       slug: String(suffix.dropFirst("Claude-".count)), error: nil)
            } catch {
                return ClaudeLegacyApp(name: name, bundlePath: bundle.path, dataDirectory: nil, slug: nil, error: error.localizedDescription)
            }
        }
    }

    struct Staged: Sendable {
        let bundle: URL
        let stamp: ClaudeAppStamp
    }

    func stage(_ profile: ClaudeAppProfile, signing: ClaudeAppSigningChoice,
               progress: @MainActor @Sendable (ClaudeAppInstallStep) -> Void) async throws -> Staged {
        _ = try profile.validated()
        let version = try requireSource()
        try requireSafe(paths.applications)
        try files.createDirectory(at: paths.applications, withIntermediateDirectories: true)
        let temporary = paths.applications.appendingPathComponent(".Claude (\(profile.name)).app.tmp-\(UUID().uuidString)")
        do {
            await progress(.copying)
            _ = try ClaudeAppCommand.run("/bin/cp", ["-cR", Self.source.path, temporary.path])
            await progress(.applyingIcon)
            let icon = try ClaudeAppIcon.icns(badge: profile.badge, colorHex: profile.colorHex)
            try replaceResources(in: temporary, icon: icon, name: profile.name)
            let infoURL = temporary.appendingPathComponent("Contents/Info.plist")
            try requireSafe(infoURL)
            let transformed = ClaudeAppSigning.cloneInfo(try info(at: temporary), name: profile.name, slug: profile.id)
            try PropertyListSerialization.data(fromPropertyList: transformed, format: .xml, options: 0)
                .write(to: infoURL, options: .atomic)
            await progress(.signing)
            // stdout must contain only the plist; codesign diagnostics use stderr.
            let raw = try ClaudeAppCommand.run("/usr/bin/codesign", ["-d", "--entitlements", ":-", "--xml", Self.source.path],
                                               includeStandardError: false)
            guard let original = try PropertyListSerialization.propertyList(from: Data(raw.utf8), format: nil) as? [String: Any] else {
                throw ClaudeAppFailure(String(localized: "Could not read Claude’s signing entitlements."))
            }
            let entitlements = try PropertyListSerialization.data(fromPropertyList: ClaudeAppSigning.filteredEntitlements(original),
                                                                  format: .xml, options: 0)
            let entitlementURL = files.temporaryDirectory.appendingPathComponent("claude-app-entitlements-\(UUID().uuidString).plist")
            try entitlements.write(to: entitlementURL, options: .withoutOverwriting)
            // Never use --deep: nested Anthropic-signed code must remain intact.
            func sign(_ argument: String) throws {
                _ = try ClaudeAppCommand.run("/usr/bin/codesign", ["--force", "--sign", argument, "--options", "runtime",
                                                                "--entitlements", entitlementURL.path, temporary.path])
                _ = try ClaudeAppCommand.run("/usr/bin/codesign", ["-v", "--strict", temporary.path])
            }
            let actualSigning = try signing.sign(using: sign)
            if let fallback = actualSigning.fallbackReason {
                Logger(subsystem: "com.heng.claude-usage-widget", category: "ClaudeApps")
                    .warning("Ad-hoc signing fallback for \(profile.id, privacy: .public): \(fallback, privacy: .public)")
            }
            let details = try ClaudeAppCommand.run("/usr/bin/codesign", ["-d", "--verbose=4", temporary.path])
            guard let hashLine = details.components(separatedBy: .newlines).first(where: { $0.hasPrefix("CDHash=") }) else {
                throw ClaudeAppFailure(String(localized: "Could not read the Claude app’s signature."))
            }
            return Staged(bundle: temporary, stamp: ClaudeAppStamp(sourceVersion: version, icnsSHA256: Self.hash(icon),
                signedAt: Date(), entitlementsSHA256: Self.hash(entitlements), signingMode: actualSigning.mode,
                bundleIdentifier: ClaudeAppSigning.bundleIdentifier(slug: profile.id),
                signatureHash: String(hashLine.dropFirst("CDHash=".count)), signingFallback: actualSigning.fallbackReason))
        } catch {
            if files.fileExists(atPath: temporary.path) { _ = try? archive(temporary, name: "incomplete-\(profile.name)") }
            throw error
        }
    }

    @discardableResult
    private func replaceResources(in bundle: URL, icon: Data, name: String) throws -> [(URL, URL)] {
        let resources = bundle.appendingPathComponent("Contents/Resources")
        let assets = resources.appendingPathComponent("Assets.car")
        let destination = resources.appendingPathComponent("electron.icns")
        try requireSafe(assets)
        try requireSafe(destination)
        // Move old resources out of the bundle instead of deleting them.
        var moved: [(URL, URL)] = []
        do {
            for resource in [assets, destination] where files.fileExists(atPath: resource.path) {
                moved.append((resource, try archive(resource, name: "\(name)-\(resource.deletingPathExtension().lastPathComponent)")))
            }
            try icon.write(to: destination, options: .atomic)
            return moved
        } catch {
            for (original, backup) in moved.reversed() where !files.fileExists(atPath: original.path) {
                try? files.moveItem(at: backup, to: original)
            }
            throw error
        }
    }

    func publish(_ staged: Staged, profile: ClaudeAppProfile, previous: ClaudeAppProfile?, profiles: [ClaudeAppProfile]) throws {
        let target = paths.bundle(profile)
        let previousBundle = previous.map(paths.bundle)
        for url in [target, paths.data(profile.id), paths.store, paths.stamp(profile.id)] { try requireSafe(url) }
        // Capture metadata before changing anything so failed writes can roll back.
        let stampURL = paths.stamp(profile.id)
        let oldStamp = files.fileExists(atPath: stampURL.path) ? try Data(contentsOf: stampURL) : nil
        var moved: [(URL, URL)] = []
        var published = false
        do {
            var originals = previousBundle.map { [$0] } ?? []
            if !originals.contains(target) { originals.append(target) }
            for original in originals where files.fileExists(atPath: original.path) {
                moved.append((original, try archive(original, name: original.deletingPathExtension().lastPathComponent)))
            }
            try files.moveItem(at: staged.bundle, to: target)
            published = true
            try files.createDirectory(at: paths.data(profile.id), withIntermediateDirectories: true)
            try saveStamp(staged.stamp, slug: profile.id)
            try ClaudeAppStore.write(profiles, to: paths.store)
        } catch {
            if published { _ = try? archive(target, name: "incomplete-\(profile.name)") }
            for (original, backup) in moved.reversed() where !files.fileExists(atPath: original.path) {
                try? files.moveItem(at: backup, to: original)
            }
            if let oldStamp { try? oldStamp.write(to: stampURL, options: .atomic) }
            else if files.fileExists(atPath: stampURL.path) { _ = try? archive(stampURL, name: "incomplete-\(profile.id)-stamp") }
            if files.fileExists(atPath: staged.bundle.path) { _ = try? archive(staged.bundle, name: "incomplete-\(profile.name)") }
            throw error
        }
        // Registration failure leaves a valid, committed bundle available to retry.
        try refreshIconCache(target)
    }

    func stamp(_ slug: String) -> ClaudeAppStamp? {
        guard let data = try? Data(contentsOf: paths.stamp(slug)) else { return nil }
        return try? JSONDecoder().decode(ClaudeAppStamp.self, from: data)
    }

    func signature(at bundle: URL) -> ClaudeAppSignature {
        guard files.fileExists(atPath: bundle.appendingPathComponent("Contents/_CodeSignature/CodeResources").path) else { return .missing }
        do {
            _ = try ClaudeAppCommand.run("/usr/bin/codesign", ["-v", "--strict", bundle.path])
            let details = try ClaudeAppCommand.run("/usr/bin/codesign", ["-d", "--verbose=2", bundle.path])
            return details.contains("Signature=adhoc") ? .adhocOK : .identityOK
        } catch { return .broken }
    }

    func needsRepair(_ profile: ClaudeAppProfile, signingMode: String) throws -> Bool {
        let bundle = paths.bundle(profile)
        try requireSafe(bundle)
        guard files.fileExists(atPath: bundle.path), let stamp = stamp(profile.id),
              stamp.signedAt != nil, stamp.entitlementsSHA256 != nil, stamp.signatureHash != nil else { return true }
        if stamp.needsSigningMigration(slug: profile.id, signingMode: signingMode) { return true }
        if try info(at: bundle)["CFBundleIdentifier"] as? String != ClaudeAppSigning.bundleIdentifier(slug: profile.id) { return true }
        if stamp.sourceVersion != (try requireSource()) || !signature(at: bundle).isValid { return true }
        if files.fileExists(atPath: bundle.appendingPathComponent("Contents/Resources/Assets.car").path) { return true }
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Resources/electron.icns")) else { return true }
        return Self.hash(data) != stamp.icnsSHA256
    }

    func removedApps() throws -> [ClaudeRemovedApp] {
        try requireSafe(paths.removed)
        guard files.fileExists(atPath: paths.removed.path) else { return [] }
        return try files.contentsOfDirectory(at: paths.removed, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            .filter { $0.pathExtension == "app" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.sorted { $0.path < $1.path }.map { url in
                try requireSafe(url)
                let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
                guard let enumerator = files.enumerator(at: url, includingPropertiesForKeys: keys) else {
                    throw ClaudeAppFailure(String(localized: "Could not read the old app copies."))
                }
                var bytes: Int64 = 0
                for case let item as URL in enumerator {
                    let values = try item.resourceValues(forKeys: Set(keys))
                    if values.isSymbolicLink == true { enumerator.skipDescendants() }
                    else if values.isRegularFile == true { bytes += Int64(values.fileSize ?? 0) }
                }
                return ClaudeRemovedApp(url: url, bytes: bytes)
            }
    }

    func remove(_ profile: ClaudeAppProfile, profiles: [ClaudeAppProfile]) throws {
        try requireSafe(paths.store)
        let bundle = paths.bundle(profile)
        let archived = files.fileExists(atPath: bundle.path) ? try archive(bundle, name: profile.name) : nil
        do { try ClaudeAppStore.write(profiles, to: paths.store) }
        catch {
            if let archived { try? files.moveItem(at: archived, to: bundle) }
            throw error
        }
        // The profile directory and stamp remain intact, including all sign-in data.
    }

    private func saveStamp(_ stamp: ClaudeAppStamp, slug: String) throws {
        let url = paths.stamp(slug)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(stamp).write(to: url, options: .atomic)
    }

    private func refreshIconCache(_ bundle: URL) throws {
        _ = try ClaudeAppCommand.run("/usr/bin/touch", [bundle.path])
        _ = try ClaudeAppCommand.run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", ["-f", bundle.path])
    }

    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

@MainActor
final class ClaudeAppInstaller {
    let disk: ClaudeAppDisk
    private let defaults: UserDefaults
    init(paths: ClaudeAppPaths, defaults: UserDefaults = .standard) {
        disk = ClaudeAppDisk(paths: paths)
        self.defaults = defaults
    }

    func signingChoice() async throws -> ClaudeAppSigningChoice {
        let preference = defaults.string(forKey: "claudeAppsSigning") ?? "auto"
        return try await Task.detached { try ClaudeAppSigningIdentity.resolve(preference: preference) }.value
    }

    private func requireStopped(_ profile: ClaudeAppProfile) throws {
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated &&
            (app.bundleIdentifier?.hasPrefix(ClaudeAppDisk.bundleID) == true || app.bundleURL?.standardizedFileURL == ClaudeAppDisk.source) {
            if (try? ClaudeAppRuntime.arguments(of: app.processIdentifier)) == nil, !app.isTerminated {
                throw ClaudeAppFailure(String(localized: "Could not read the Claude process arguments."))
            }
        }
        if !ClaudeAppRuntime.applications(profile: profile, paths: disk.paths).isEmpty ||
            ClaudeAppRuntime.bundleIsRunning(disk.paths.bundle(profile)) {
            throw ClaudeAppFailure(String(localized: "Quit this Claude app before replacing or removing it."))
        }
    }

    func install(_ profile: ClaudeAppProfile,
                 progress: @escaping @MainActor @Sendable (ClaudeAppInstallStep) -> Void = { _ in }) async throws {
        let lock = try ClaudeAppMutationLock(disk: disk)
        defer { lock.unlock() }
        let disk = disk
        var profiles = try ClaudeAppStore.read(from: disk.paths.store)
        let previous = profiles.first { $0.id == profile.id }
        profiles.removeAll { $0.id == profile.id }
        profiles.append(profile)
        try ClaudeAppStore.validate(profiles)
        try requireStopped(profile)
        if let previous { try requireStopped(previous) }
        // A rename may not replace an unrelated app at the new path.
        if let previous, previous.name != profile.name,
           FileManager.default.fileExists(atPath: disk.paths.bundle(profile).path),
           try !disk.sameFile(disk.paths.bundle(previous), disk.paths.bundle(profile)) {
            throw ClaudeAppsError.duplicateProfile
        }
        let signing = try await signingChoice()
        let staged = try await Task.detached { try await disk.stage(profile, signing: signing, progress: progress) }.value
        do {
            try requireStopped(profile)
            if let previous { try requireStopped(previous) }
        } catch {
            _ = try? await Task.detached { try disk.archive(staged.bundle, name: "incomplete-\(profile.name)") }.value
            throw error
        }
        progress(.registering)
        let updated = profiles
        do {
            try await Task.detached { try disk.publish(staged, profile: profile, previous: previous, profiles: updated) }.value
        } catch {
            if FileManager.default.fileExists(atPath: staged.bundle.path) {
                _ = try? await Task.detached { try disk.archive(staged.bundle, name: "incomplete-\(profile.name)") }.value
            }
            throw error
        }
    }

    func remove(_ profile: ClaudeAppProfile) async throws {
        let lock = try ClaudeAppMutationLock(disk: disk)
        defer { lock.unlock() }
        try requireStopped(profile)
        let disk = disk
        let remaining = try ClaudeAppStore.read(from: disk.paths.store).filter { $0.id != profile.id }
        try await Task.detached { try disk.remove(profile, profiles: remaining) }.value
    }

    func convert(_ legacy: ClaudeLegacyApp) async throws {
        guard let slug = legacy.slug, let directory = legacy.dataDirectory, directory == disk.paths.data(slug).path else {
            throw ClaudeAppFailure(legacy.error ?? String(localized: "The old launcher has no readable profile directory."))
        }
        try await install(ClaudeAppProfile(id: slug, name: legacy.name, badge: .glyph("star-fill"), colorHex: "FF8A00"))
    }
}

/// Serialize mutations across the UI, repair timer, and fleet CLI processes.
/// A contended lock is reported immediately, so Settings never blocks on it.
final class ClaudeAppMutationLock {
    private var descriptor: Int32

    init(disk: ClaudeAppDisk) throws {
        let file = disk.paths.storage.appendingPathComponent("claude-apps.lock")
        try disk.requireSafe(file)
        try FileManager.default.createDirectory(at: disk.paths.storage, withIntermediateDirectories: true)
        descriptor = Darwin.open(file.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw ClaudeAppFailure(String(localized: "Could not lock the Claude Apps profile store.")) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(descriptor)
            descriptor = -1
            throw ClaudeAppFailure(String(localized: "Another Claude Apps operation is in progress. Try again shortly."))
        }
    }

    func unlock() {
        guard descriptor >= 0 else { return }
        _ = flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
        descriptor = -1
    }

    deinit { if descriptor >= 0 { Darwin.close(descriptor) } }
}
