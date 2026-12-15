import Foundation
import Testing
@testable import UsageKit

struct ClaudeAppsTests {
    @Test func entitlementsDropAllRestrictedKeysAndRetainRuntimePermissions() throws {
        let input: [String: Any] = [
            "com.apple.application-identifier": "TEAM.app", "com.apple.developer.team-identifier": "TEAM",
            "com.apple.developer.associated-domains": ["applinks:example.test"],
            "com.apple.developer.future-entitlement": true, "keychain-access-groups": ["TEAM.group"],
            "com.apple.security.cs.allow-jit": true, "com.apple.security.cs.disable-library-validation": false,
            "com.apple.security.device.camera": true, "unrelated": ["nested": "preserved"],
        ]
        let result = ClaudeAppSigning.filteredEntitlements(input)
        #expect(!result.keys.contains { $0.hasPrefix("com.apple.developer.") })
        #expect(result["com.apple.application-identifier"] == nil && result["keychain-access-groups"] == nil)
        #expect(result["com.apple.security.cs.disable-library-validation"] as? Bool == true)
        #expect(result["com.apple.security.cs.allow-jit"] as? Bool == true)
        #expect(result["com.apple.security.device.camera"] as? Bool == true)
        #expect(result["unrelated"] as? [String: String] == ["nested": "preserved"])
        #expect(input["com.apple.security.cs.disable-library-validation"] as? Bool == false)
        #expect(ClaudeAppSigning.filteredEntitlements([:]).count == 1)
        let encoded = try PropertyListSerialization.data(fromPropertyList: result, format: .xml, options: 0)
        #expect(try PropertyListSerialization.propertyList(from: encoded, format: nil) is [String: Any])
    }

    @Test func cloneInfoGivesEachAccountAnIdentityAndPreservesExecutableAndVersions() {
        let original: [String: Any] = [
            "CFBundleIdentifier": "com.anthropic.claudefordesktop", "CFBundleExecutable": "Claude",
            "CFBundleVersion": "1234", "CFBundleShortVersionString": "19.1", "CFBundleName": "Claude",
            "CFBundleURLTypes": [["CFBundleURLSchemes": ["claude", "msauth"]]],
            "CFBundleDocumentTypes": [["CFBundleTypeExtensions": ["dxt"]]],
            "CFBundleDisplayName": "Claude", "unrelated": ["preserved"],
        ]
        let result = ClaudeAppSigning.cloneInfo(original, name: "Work", slug: "work-1")
        #expect(result["CFBundleIdentifier"] as? String == "com.anthropic.claudefordesktop.account.work-1")
        #expect(original["CFBundleIdentifier"] as? String == "com.anthropic.claudefordesktop")
        #expect(result["CFBundleDisplayName"] as? String == "Claude (Work)")
        #expect(result["CFBundleURLTypes"] == nil && result["CFBundleDocumentTypes"] == nil)
        for key in ["CFBundleExecutable", "CFBundleVersion", "CFBundleShortVersionString", "CFBundleName"] {
            #expect(result[key] as? String == original[key] as? String)
        }
        #expect(result["unrelated"] as? [String] == ["preserved"])
        #expect(original["CFBundleURLTypes"] != nil)
        #expect(ClaudeAppSigning.cloneInfo([:], name: "Personal", slug: "personal").count == 2)
    }

    @Test func identityParserExcludesRevokedExpiredMalformedAndSummaryLines() throws {
        let valid = String(repeating: "A1", count: 20)
        let second = String(repeating: "b2", count: 20)
        let output = """
          1) \(valid) "Apple Development: Example (NOTTHETEAM)"
          2) \(second) "Another identity"
          3) \(valid) "Revoked" (CSSMERR_TP_CERT_REVOKED)
          4) \(valid) "Expired" (CSSMERR_TP_CERT_EXPIRED)
          5) AABB "Truncated"
          6) \(valid) "Trailing junk" untrusted
             2 valid identities found
        """
        let identities = ClaudeAppSigning.validIdentities(in: output)
        #expect(identities.map(\.sha1) == [valid, second.uppercased()])
        #expect(identities.first?.name == "Apple Development: Example (NOTTHETEAM)")
        #expect(identities.first?.mode == "identity:A1A1A1A1A1A1")
        #expect(ClaudeAppSigning.validIdentities(in: "0 valid identities found").isEmpty)
        #expect(ClaudeAppSigning.isSHA1(second))
        for bad in ["auto", "adhoc", String(repeating: "X", count: 40), valid + " ", String(valid.dropLast())] {
            #expect(!ClaudeAppSigning.isSHA1(bad))
        }
    }

    @Test func oldStampsMigrateAndSignatureRevisionsOnlyChangeWithCodeOrIdentity() throws {
        for json in [#"{"sourceVersion":"19.1","icnsSHA256":"icon"}"#,
                     #"{"sourceVersion":"19.1","icnsSHA256":"icon","signedAt":0,"entitlementsSHA256":"entitlements"}"#] {
            let old = try JSONDecoder().decode(ClaudeAppStamp.self, from: Data(json.utf8))
            #expect(old.needsSigningMigration(slug: "work", signingMode: "adhoc"))
            #expect(old.permissionsRevision == nil)
        }
        func stamp(mode: String = "adhoc", hash: String = "code", date: Date = .distantPast) -> ClaudeAppStamp {
            ClaudeAppStamp(sourceVersion: "19.1", icnsSHA256: "icon", signedAt: date,
                           entitlementsSHA256: "entitlements", signingMode: mode,
                           bundleIdentifier: ClaudeAppSigning.bundleIdentifier(slug: "work"), signatureHash: hash)
        }
        let current = stamp()
        #expect(!current.needsSigningMigration(slug: "work", signingMode: "adhoc"))
        #expect(current.needsSigningMigration(slug: "work", signingMode: "identity:123456789ABC"))
        #expect(current.needsSigningMigration(slug: "personal", signingMode: "adhoc"))
        #expect(stamp(mode: "identity:123456789ABC").needsSigningMigration(slug: "work", signingMode: "adhoc"))
        #expect(stamp(mode: "identity:123456789ABC").needsSigningMigration(slug: "work", signingMode: "identity:ABCDE1234567"))
        #expect(current.permissionsRevision == stamp(date: .distantFuture).permissionsRevision)
        #expect(current.permissionsRevision != stamp(hash: "updated").permissionsRevision)
        #expect(current.permissionsRevision != stamp(mode: "identity:123456789ABC").permissionsRevision)
        let decoded = try JSONDecoder().decode(ClaudeAppStamp.self, from: JSONEncoder().encode(current))
        #expect(decoded.permissionsRevision == current.permissionsRevision)
        #expect(decoded.signingMode == "adhoc")
    }

    @Test func signInChecksOnlyTopLevelTokenCacheKeys() {
        for value in [#"{"oauth:tokenCacheV2":null}"#, #"{"oauth:tokenCache":{}}"#, #"{"oauth:tokenCacheV2":""}"#] {
            #expect(ClaudeAppSignIn.isSignedIn(config: Data(value.utf8)))
        }
        #expect(!ClaudeAppSignIn.isSignedIn(config: nil))
        for value in ["", "{", "[]", "null", "{}", #"{"nested":{"oauth:tokenCache":true}}"#, #"{"oauth:tokenCacheV3":true}"#] {
            #expect(!ClaudeAppSignIn.isSignedIn(config: Data(value.utf8)))
        }
    }

    private func fixtureDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeAppsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url // Preserve fixtures; never delete sign-in folders or test evidence.
    }

    @Test func profilesValidateNormalizeAndRoundTrip() throws {
        let profile = ClaudeAppProfile(id: "work-1", name: " Work ", badge: .letters(" ph "), colorHex: "3e63dd")
        #expect(try profile.validated().badge == .letters("PH"))
        #expect(profile.name == "Work" && profile.colorHex == "#3E63DD")
        for slug in ["", "main", "Main", "-work", "work_1", "a/b", "a\n", String(repeating: "a", count: 25)] {
            #expect(!ClaudeAppProfile.validSlug(slug))
        }
        #expect(ClaudeAppProfile.validSlug(String(repeating: "a", count: 24)))
        #expect(ClaudeAppProfile.slug(from: "  My Wörk App ") == "my-work-app")
        for badge in [Badge.letters(""), .letters("abc"), .letters("a b"), .glyph("star-line")] {
            #expect(throws: ClaudeAppsError.self) {
                try ClaudeAppProfile(id: "x", name: "x", badge: badge, colorHex: "FF8A00").validated()
            }
        }
        #expect(throws: ClaudeAppsError.self) {
            try ClaudeAppProfile(id: "x", name: "../bad", badge: .glyph("star-fill"), colorHex: "FF8A00").validated()
        }
        for color in ["000000", "##FF8A00", "F#F8A00"] {
            #expect(throws: ClaudeAppsError.self) {
                try ClaudeAppProfile(id: "x", name: "x", badge: .glyph("star-fill"), colorHex: color).validated()
            }
        }
        let root = try fixtureDirectory()
        let paths = ClaudeAppPaths(home: root)
        #expect(paths.bundle(profile).lastPathComponent == "Claude (Work).app")
        #expect(paths.data(profile.id).lastPathComponent == "Claude-work-1")
        try ClaudeAppStore.write([profile], to: paths.store)
        #expect(try ClaudeAppStore.read(from: paths.store) == [profile])
        #expect(throws: ClaudeAppsError.self) { try ClaudeAppStore.write([profile, profile], to: paths.store) }
        #expect(try ClaudeAppStore.read(from: paths.store) == [profile])
        let duplicate = ClaudeAppProfile(id: "other", name: "WORK", badge: .glyph("star-fill"), colorHex: "FF8A00")
        #expect(throws: ClaudeAppsError.self) { try ClaudeAppStore.validate([profile, duplicate]) }
        try Data("{}".utf8).write(to: paths.store)
        #expect(throws: ClaudeAppsError.self) { try ClaudeAppStore.read(from: paths.store) }
        #expect(ClaudeAppPalette.glyphs.count == 24 && Set(ClaudeAppPalette.glyphs.map(\.name)).count == 24)
        #expect(ClaudeAppPalette.colors.count == 8)
    }

    @Test func configPreservesKeysAndOneBackupPerDay() throws {
        let root = try fixtureDirectory()
        #expect(try ClaudeDesktopConfig.menuBarEnabled(in: root))
        let file = ClaudeDesktopConfig.file(in: root)
        let original = Data(#"{"mcpServers":{"local":{"args":["x",3]}},"preferences":{"theme":"dark"},"unknown":null}"#.utf8)
        try original.write(to: file)
        #expect(try ClaudeDesktopConfig.menuBarEnabled(in: root))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let zone = try #require(TimeZone(secondsFromGMT: 0))
        try ClaudeDesktopConfig.setMenuBarEnabled(false, in: root, now: now, timeZone: zone)
        #expect(try !ClaudeDesktopConfig.menuBarEnabled(in: root))
        let changed = try Data(contentsOf: file)
        let object = try #require(JSONSerialization.jsonObject(with: changed) as? [String: Any])
        #expect((object["preferences"] as? [String: Any])?["theme"] as? String == "dark")
        #expect(object["mcpServers"] is [String: Any] && object["unknown"] is NSNull)
        try ClaudeDesktopConfig.setMenuBarEnabled(true, in: root, now: now.addingTimeInterval(10), timeZone: zone)
        let backups = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.path.contains(".bak-") }
        #expect(backups.count == 1)
        #expect(try Data(contentsOf: #require(backups.first)) == original)
        try ClaudeDesktopConfig.setMenuBarEnabled(false, in: root, now: now.addingTimeInterval(86_400), timeZone: zone)
        #expect(try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.path.contains(".bak-") }.count == 2)
    }

    @Test func malformedOrEmptyConfigIsNeverOverwritten() throws {
        for contents in ["", "{", "[]", "null", #"{"preferences":[]}"#] {
            let root = try fixtureDirectory()
            let file = ClaudeDesktopConfig.file(in: root)
            let bytes = Data(contents.utf8)
            try bytes.write(to: file)
            #expect(throws: ClaudeAppsError.self) { try ClaudeDesktopConfig.setMenuBarEnabled(false, in: root) }
            #expect(throws: ClaudeAppsError.self) { try ClaudeDesktopConfig.menuBarEnabled(in: root) }
            #expect(try Data(contentsOf: file) == bytes)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
        }
    }

    @Test func kernelArgvFixtureIgnoresEnvironmentAndPadding() throws {
        let url = try #require(Bundle.module.url(forResource: "claude-procargs", withExtension: "bin"))
        let data = try Data(contentsOf: url)
        #expect(ClaudeProcessArguments.userDataDirectory(in: data) == "/fixture/Library/Application Support/Claude-work")
        #expect(ClaudeProcessArguments.parse(data)?.count == 3)
        var argc = Int32(1)
        var plain = withUnsafeBytes(of: &argc) { Data($0) }
        plain.append(Data("/Applications/Claude.app/Contents/MacOS/Claude\0\0Claude\0--user-data-dir=environment-only\0".utf8))
        #expect(ClaudeProcessArguments.userDataDirectory(in: plain) == nil)
        #expect(ClaudeProcessArguments.parse(Data(data.prefix(12))) == nil)
        #expect(ClaudeProcessArguments.parse(Data()) == nil)
        #expect(ClaudeProcessArguments.parse(Data([255, 255, 255, 255, 0])) == nil)
        #expect(ClaudeProcessArguments.userDataDirectory(in: ["Claude", "--user-data-dir="]) == "")
    }

    @Test func cropExcludesShadowAndHandlesPaddedRows() {
        var pixels = [UInt8](repeating: 0, count: 6 * 24)
        pixels[3] = 250 // Shadow threshold is strictly greater than 250.
        for y in 1...4 {
            for x in 1...3 { pixels[y * 24 + x * 4 + 3] = 251 }
        }
        #expect(ClaudeIconCrop.bounds(rgba: pixels, width: 5, height: 6, bytesPerRow: 24) == .init(x: 1, y: 1, width: 3, height: 4))
        #expect(ClaudeIconCrop.bounds(rgba: [0, 0, 0, 255], width: 1, height: 1) == .init(x: 0, y: 0, width: 1, height: 1))
        #expect(ClaudeIconCrop.bounds(rgba: [0, 0, 0, 250], width: 1, height: 1) == nil)
        #expect(ClaudeIconCrop.bounds(rgba: pixels, width: Int.max, height: 1) == nil)
        #expect(ClaudeIconCrop.bounds(rgba: pixels, width: 5, height: 7, bytesPerRow: 24) == nil)
    }

    @Test func legacyScriptPathIncludesSpaces() {
        let path = "/Users/example/Library/Application Support/Claude-work"
        #expect(ClaudeLegacyLauncher.dataDirectory(in: "do shell script \"open -n -a /Applications/Claude.app --args '--user-data-dir=\(path)'\"") == path)
        #expect(ClaudeLegacyLauncher.dataDirectory(in: "do shell script \"open --args \\\"--user-data-dir=\(path)\\\"\"") == path)
        #expect(ClaudeLegacyLauncher.dataDirectory(in: "open --args --user-data-dir='\(path)'") == path)
        #expect(ClaudeLegacyLauncher.dataDirectory(in: "open Claude") == nil)
    }
}
