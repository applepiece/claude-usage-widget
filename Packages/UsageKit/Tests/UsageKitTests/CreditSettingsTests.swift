import Foundation
import Testing
@testable import UsageKit

@Suite struct CreditSettingsTests {
    @Test func keyPathsRejectTraversalAndKeepLedgerNamespace() throws {
        let directory = URL(fileURLWithPath: "/fixture/api-credits")
        #expect(try AdminKeyPath.url(ledgerAccount: "widget:app_work", directory: directory).path ==
                "/fixture/api-credits/widget:app_work-admin.key")
        for name in ["", "..", "a..b", "../key", "a/key", "a\\key", "/key", "a\n", "a\0", "a b", ".key", String(repeating: "x", count: 181)] {
            #expect(throws: AdminKeyError.self) { try AdminKeyPath.filename(ledgerAccount: name) }
        }
    }

    @Test func keyStorageIsPrivateAndRemovalPreservesBytes() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let store = AdminKeyStore(directory: root.appendingPathComponent("api-credits"))
        let ledger = "widget:app_work"
        let file = try AdminKeyPath.url(ledgerAccount: ledger, directory: store.directory)
        #expect(!store.contains(ledgerAccount: ledger))
        try store.set("synthetic-first", ledgerAccount: ledger)
        #expect(store.contains(ledgerAccount: ledger))
        #expect(try FileManager.default.attributesOfItem(atPath: store.directory.path)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        try store.set("synthetic-second", ledgerAccount: ledger)
        #expect(try String(contentsOf: file, encoding: .utf8) == "synthetic-second")
        try store.remove(ledgerAccount: ledger)
        #expect(!store.contains(ledgerAccount: ledger))
        let archived = try FileManager.default.contentsOfDirectory(at: store.directory.appendingPathComponent("removed"), includingPropertiesForKeys: nil)
        #expect(archived.count == 2)
        #expect(try Set(archived.map { try String(contentsOf: $0, encoding: .utf8) }) == ["synthetic-first", "synthetic-second"])
        for url in archived { #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600) }
        for key in ["", "white space", "line\nbreak", "trailing\n"] {
            #expect(throws: AdminKeyError.self) { try store.set(key, ledgerAccount: ledger) }
        }
    }

    @Test func keyStorageRefusesSymlinks() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("outside")
        try Data("unchanged".utf8).write(to: target)
        let store = AdminKeyStore(directory: root.appendingPathComponent("keys"))
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: false)
        let key = try AdminKeyPath.url(ledgerAccount: "anthropic", directory: store.directory)
        try FileManager.default.createSymbolicLink(at: key, withDestinationURL: target)
        #expect(!store.contains(ledgerAccount: "anthropic"))
        #expect(throws: AdminKeyError.self) { try store.set("synthetic", ledgerAccount: "anthropic") }
        #expect(throws: AdminKeyError.self) { try store.remove(ledgerAccount: "anthropic") }
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: store.directory)
        #expect(throws: AdminKeyError.self) { try AdminKeyStore(directory: alias).set("synthetic", ledgerAccount: "openai") }
        #expect(try String(contentsOf: target, encoding: .utf8) == "unchanged")
    }

    @Test func attentionOnlyWhenNeeded() {
        #expect(SettingsAttention(.ok) == nil)
        #expect(SettingsAttention(.stale) == .stale)
        #expect(SettingsAttention(.tokenRejected) == .signedOut)
        #expect(SettingsAttention(.error) == .error)
    }

    @Test func balancesKeepCentsAndEstimateMarker() {
        #expect(CreditSettingsFormatting.balance(123.45, estimated: false) == "$123.45")
        #expect(CreditSettingsFormatting.balance(0, estimated: true) == "≈$0.00")
        #expect(CreditSettingsFormatting.balance(1.999, estimated: false) == "$2.00")
        for value in [nil, Double.nan, .infinity] { #expect(CreditSettingsFormatting.balance(value, estimated: true) == "—") }
    }

    @Test func creationResponseCarriesKeyLocationWithoutSecret() throws {
        let data = Data(#"{"ok":true,"provider":{"id":"app_work","label":"Work","ledger_account":"widget:app_work"}}"#.utf8)
        let response = try JSONDecoder().decode(AccountManagementResponse.self, from: data)
        #expect(response.provider?.ledgerAccount == "widget:app_work")
        var draft = CreditProviderDraft()
        draft.label = "Work"; draft.balance = "12"
        let body = try #require(JSONSerialization.jsonObject(with: draft.jsonBody()) as? [String: Any])
        #expect(Set(body.keys) == ["type", "label", "console_url", "balance"])
    }
}
