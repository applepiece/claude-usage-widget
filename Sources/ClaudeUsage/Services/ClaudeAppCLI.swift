import AppKit
import UsageKit
import os

@MainActor
enum ClaudeAppCLI {
    static func run(_ arguments: [String], isQA: Bool) async -> Int32 {
        do {
            guard let command = arguments.first else { throw usage() }
            let rest = Array(arguments.dropFirst())
            let paths = ClaudeAppPaths(home: isQA ? URL(fileURLWithPath: "/ClaudeApps-QA") : FileManager.default.homeDirectoryForCurrentUser)
            let installer = ClaudeAppInstaller(paths: paths)
            switch command {
            case "list":
                guard rest.isEmpty else { throw usage() }
                let model = ClaudeAppsModel(isQA: isQA, defaults: .standard)
                await model.refresh()
                if let error = model.error { throw ClaudeAppFailure(error) }
                func entry(_ row: ClaudeAppRow) throws -> [String: Any] {
                    var value: [String: Any] = ["id": row.id, "name": row.name, "bundlePath": row.bundlePath,
                                                "dataDirectory": row.dataDirectory as Any? ?? NSNull(),
                                                "menuBarEnabled": row.menuBarEnabled, "running": row.running, "version": row.version,
                                                "signedIn": row.signedIn, "signature": row.isMain ? NSNull() : row.signature.rawValue as Any,
                                                "sourceVersion": row.sourceVersion as Any? ?? NSNull(), "updateReady": row.updateReady,
                                                "bundleIdentifier": row.bundleIdentifier as Any? ?? NSNull(),
                                                "signingMode": row.signingMode as Any? ?? NSNull()]
                    if let profile = row.profile {
                        value["badge"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(profile.badge))
                        value["colorHex"] = profile.colorHex
                    }
                    if let legacy = row.legacy { value["slug"] = legacy.slug as Any? ?? NSNull() }
                    if let error = row.error { value["error"] = error }
                    return value
                }
                let output: [String: Any] = [
                    "main": try model.rows.first(where: \.isMain).map(entry) as Any? ?? NSNull(),
                    "profiles": try model.rows.filter { $0.profile != nil }.map(entry),
                    "legacyLaunchers": try model.rows.filter { $0.legacy != nil }.map(entry),
                ]
                try printJSON(output)
            case "render":
                let options = try options(rest, allowed: ["--glyph", "--letters", "--color", "--out"])
                guard let output = options["--out"] else { throw usage() }
                let badge = try badge(options)
                guard let color = options["--color"] else { throw usage() }
                let image = try ClaudeAppIcon.render(badge: badge, colorHex: color, isQA: isQA)
                try ClaudeAppIcon.writePNG(image, to: URL(fileURLWithPath: output))
            case "install":
                guard !isQA else { throw qaMutation() }
                guard let slug = rest.first else { throw usage() }
                let options = try options(Array(rest.dropFirst()), allowed: ["--name", "--glyph", "--letters", "--color"])
                guard let name = options["--name"], let color = options["--color"] else { throw usage() }
                let profile = try ClaudeAppProfile(id: slug, name: name, badge: badge(options), colorHex: color).validated()
                try await installer.install(profile)
                try printJSON(["installed": profile.id, "bundlePath": paths.bundle(profile).path])
            case "rebuild", "open", "permissions":
                guard !isQA else { throw qaMutation() }
                guard rest.count == 1, ClaudeAppProfile.validSlug(rest[0]) else { throw usage() }
                guard let profile = try ClaudeAppStore.read(from: paths.store).first(where: { $0.id == rest[0] }) else {
                    throw ClaudeAppFailure(String(localized: "This Claude app is no longer in the profile list."))
                }
                if command == "rebuild" { try await installer.install(profile) }
                else if command == "permissions" { try ClaudeAppPermissions.open(bundle: paths.bundle(profile)) }
                else { try await ClaudeAppRuntime.open(profile, paths: paths) }
                try printJSON([command == "rebuild" ? "rebuilt" : command == "permissions" ? "permissions": "opened": profile.id])
            case "convert":
                guard !isQA else { throw qaMutation() }
                guard rest.count == 1 else { throw usage() }
                let disk = installer.disk
                let launchers = try await Task.detached { try disk.legacyApps() }.value
                guard let legacy = launchers.first(where: { $0.name == rest[0] }) else {
                    throw ClaudeAppFailure(String(localized: "The old launcher was not found."))
                }
                try await installer.convert(legacy)
                try printJSON(["converted": legacy.name])
            case "repair":
                guard !isQA else { throw qaMutation() }
                guard rest.isEmpty else { throw usage() }
                let disk = installer.disk
                let profiles = try ClaudeAppStore.read(from: paths.store)
                let signing = try await installer.signingChoice()
                var repaired: [String] = []
                for profile in profiles {
                    guard !ClaudeAppRuntime.bundleIsRunning(paths.bundle(profile)),
                          ClaudeAppRuntime.applications(profile: profile, paths: paths).isEmpty else { continue }
                    if try await Task.detached(operation: { try disk.needsRepair(profile, signingMode: signing.mode) }).value {
                        guard !ClaudeAppRuntime.bundleIsRunning(paths.bundle(profile)) else { continue }
                        try await installer.install(profile)
                        repaired.append(profile.id)
                        Logger(subsystem: "com.heng.claude-usage-widget", category: "ClaudeApps").info("Rebuilt Claude app: \(profile.id, privacy: .public)")
                    }
                }
                try printJSON(["repaired": repaired])
            case "menubar":
                guard !isQA else { throw qaMutation() }
                guard rest.count == 2, ["on", "off"].contains(rest[1]) else { throw usage() }
                let slug = rest[0]
                if slug != "main" {
                    let profiles = try ClaudeAppStore.read(from: paths.store)
                    let legacy = try installer.disk.legacyApps()
                    guard ClaudeAppProfile.validSlug(slug), profiles.contains(where: { $0.id == slug }) || legacy.contains(where: { $0.slug == slug }) else {
                        throw ClaudeAppFailure(String(localized: "This Claude app is no longer in the profile list."))
                    }
                }
                let lock = try ClaudeAppMutationLock(disk: installer.disk)
                defer { lock.unlock() }
                let directory = slug == "main" ? paths.mainData : paths.data(slug)
                try installer.disk.requireSafe(ClaudeDesktopConfig.file(in: directory))
                try ClaudeDesktopConfig.setMenuBarEnabled(rest[1] == "on", in: directory)
                try printJSON(["id": slug, "menuBarEnabled": rest[1] == "on"])
            default: throw usage()
            }
            return 0
        } catch {
            let line = error.localizedDescription.components(separatedBy: .newlines).joined(separator: " ")
            FileHandle.standardError.write(Data((line + "\n").utf8))
            return 1
        }
    }

    private static func options(_ arguments: [String], allowed: Set<String>) throws -> [String: String] {
        guard arguments.count.isMultiple(of: 2) else { throw usage() }
        var result: [String: String] = [:]
        for index in stride(from: 0, to: arguments.count, by: 2) {
            let key = arguments[index]
            guard allowed.contains(key), result[key] == nil, !arguments[index + 1].isEmpty else { throw usage() }
            result[key] = arguments[index + 1]
        }
        return result
    }

    private static func badge(_ options: [String: String]) throws -> Badge {
        if let glyph = options["--glyph"], options["--letters"] == nil { return .glyph(glyph) }
        if let letters = options["--letters"], options["--glyph"] == nil { return Badge.letters(letters).normalized }
        throw usage()
    }

    private static func printJSON(_ value: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }

    private static func usage() -> ClaudeAppFailure {
        ClaudeAppFailure(String(localized: "Usage: --claude-app list | install <slug> --name <Name> (--glyph <name> | --letters <XY>) --color <hex> | convert <name> | rebuild <slug> | open <slug> | permissions <slug> | repair | menubar <slug|main> on|off | render (--glyph <name> | --letters <XY>) --color <hex> --out <png>"))
    }

    private static func qaMutation() -> ClaudeAppFailure {
        ClaudeAppFailure(String(localized: "QA mode allows only list and render; no app or profile folders are changed."))
    }
}
