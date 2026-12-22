import Foundation
import Testing
@testable import UsageKit

@Suite struct AccountSetupTests {
    private func fields(_ data: Data?) throws -> [String: String] {
        try JSONDecoder().decode([String: String].self, from: #require(data))
    }

    @Test func signInRoutesAndBodies() throws {
        let draft = SignInDraft(provider: .codex, name: "Work 2", store: .app)
        let add = SignInRequest.add(draft)
        #expect(add.route == "accounts/signin")
        #expect(try fields(add.body()) == ["provider": "codex", "label": "Work 2"])
        #expect(try fields(SignInRequest.repair("a").body()) == ["account_id": "a"])
        #expect(try fields(SignInRequest.thisMac.body()) == ["purpose": "this_mac"])
        let poll = SignInRequest.poll("a&b")
        #expect(poll.query == [URLQueryItem(name: "id", value: "a&b")])
        #expect(try poll.body() == nil)
        let code = SignInRequest.code("a", "example")
        #expect(code.route == "accounts/signin/code")
        #expect(code.query.isEmpty)
        #expect(try fields(code.body()) == ["id": "a", "code": "example"])
        for action in [SignInRequest.confirm("a"), .cancel("a")] {
            #expect(try fields(action.body()) == ["id": "a"])
        }
        #expect(SignInRequest.confirm("a").route == "accounts/signin/confirm")
        #expect(SignInRequest.cancel("a").route == "accounts/signin/cancel")
    }

    @Test func namesFollowStoreAndProvider() throws {
        for provider in Provider.allCases {
            let name = "  Team  A._2 "
            #expect(SignInDraft(provider: provider, name: name, store: .app).label == "Team  A._2")
            let expected = provider == .gemini ? "team-a-2" : "Team-A._2"
            #expect(SignInDraft(provider: provider, name: name, store: .envoy).label == expected)
            for invalid in ["", "   ", ".", "..", "a/b", "sk-ant-example", String(repeating: "a", count: 25)] {
                let draft = SignInDraft(provider: provider, name: invalid, store: .envoy)
                #expect(throws: DraftValidationError.self) { try SignInRequest.add(draft).body() }
            }
        }
        #expect(SignInDraft(provider: .gemini, name: "_--", store: .envoy).label == nil)
    }

    @Test func statesAndLinks() throws {
        for state in ["starting", "waiting", "verifying", "duplicate", "ready", "failed", "cancelled"] {
            let data = Data("""
            {"signin":{"id":"a","provider":"claude","label":"team","state":"\(state)",
            "url":"https://example.invalid/auto","manual_url":"https://example.invalid/code",
            "needs_code":false,"account_id":"work","organization_new":false,"same_as":["other"],
            "email":null,"plan":null,"expires_at":"2027-12-22T00:00:00Z","error":null}}
            """.utf8)
            let result = try #require(JSONDecoder().decode(SignInResponse.self, from: data).signin)
            #expect(result.state.finished == ["ready", "failed", "cancelled"].contains(state))
            #expect(result.state.polls == !result.state.finished)
            #expect(result.link(manual: false)?.lastPathComponent == (state == "waiting" ? "auto" : nil))
            #expect(result.link(manual: true)?.lastPathComponent == (state == "waiting" ? "code" : nil))
            #expect(result.sameAs == ["other"] && result.accountID == "work")
            #expect(result.organizationNew == false && result.expiry != nil)
        }
        let data = Data("""
        {"id":"g","label":"team","provider":"gemini","state":"waiting","needs_code":true,
         "manual_url":"https://example.invalid/code","url":null}
        """.utf8)
        #expect(try JSONDecoder().decode(SignIn.self, from: data).link(manual: false)?.lastPathComponent == "code")
        let unsafe = Data(#"{"id":"a","provider":"codex","label":"team","state":"waiting","url":"file:///tmp"}"#.utf8)
        #expect(try JSONDecoder().decode(SignIn.self, from: unsafe).link(manual: false) == nil)
    }

    @Test func dismissalCancelsOnlyUnfinishedIDsIncludingLateStarts() throws {
        for state in ["starting", "waiting", "verifying", "duplicate", "ready", "failed", "cancelled"] {
            let row = try JSONDecoder().decode(SignIn.self, from: Data("""
            {"id":"session","provider":"claude","label":"work","state":"\(state)","account_id":"work"}
            """.utf8))
            var live = SignInLifecycle()
            #expect(live.receive(row) == nil)
            #expect(live.end(dismissed: true) == (row.state.finished ? nil : "session"))
            #expect(live.end(dismissed: true) == nil)
            #expect(live.closed && live.current == nil)
            var late = SignInLifecycle()
            #expect(late.end(dismissed: true) == nil)
            #expect(late.receive(row) == (row.state.finished ? nil : "session"))
            #expect(late.current == nil)
            #expect(row.initialMode(in: [], store: .app) == nil)
            let peer = UsageAccount(id: "other", label: "other", useMode: .automatic)
            #expect(row.initialMode(in: [peer], store: .envoy) == (state == "ready" ? .manual : nil))
            #expect(row.initialMode(in: [], store: .envoy) == (state == "ready" ? .automatic : nil))
        }
    }

    @Test func chromeChoicesUseDirectoryAndIgnoreBadEntries() {
        let sample = Data("""
        {"profile":{"info_cache":{"Default":{"name":"Work"},"Profile 1":{"name":"Home"},
        "Profile 2":{"name":" "},"../Other":{"name":"Other"},"Empty":null}}}
        """.utf8)
        let profiles = ChromeProfile.choices(localState: sample)
        #expect(profiles.map(\.name) == ["Home", "Work"])
        #expect(SignInBrowser.choices(profiles).map(\.preference) == ["default", "chrome:Profile 1", "chrome:Default", "copy"])
        for state in ["", "{}", #"{"profile":{"info_cache":{"Default":{"name":"Work"}}}}"#] {
            #expect(ChromeProfile.choices(localState: Data(state.utf8)).isEmpty)
        }
    }

    @Test func orderingPreservesProviderAndHiddenPositions() {
        let accounts = [UsageAccount(id: "a", label: "team"), UsageAccount(id: "hidden", label: "hidden"),
                        UsageAccount(id: "b", label: "other"), UsageAccount(id: "c", label: "third"),
                        UsageAccount(id: "d", label: "team", provider: .codex)]
        let order = AccountOrder(accounts, hidden: ["hidden"])
        #expect(order.moving("a", to: "c") == ["b", "hidden", "c", "a", "d"])
        #expect(order.moving("c", to: "a") == ["c", "hidden", "a", "b", "d"])
        #expect(order.neighbor(of: "a", offset: 1) == "b")
        #expect(order.neighbor(of: "c", offset: 1) == nil)
        for id in ["a", "hidden", "d", "missing"] { #expect(order.moving("a", to: id) == nil) }
    }

    @Test func syncAndManagement() throws {
        let setup = try JSONDecoder().decode(AccountSetup.self, from: Data("""
        {"providers":{"claude":{"available":true,"store":"envoy"},"gemini":{"available":false,"store":"app"}},
        "sync":{"hosts":[{"host":"example.invalid","pending":2,"error":null}]}}
        """.utf8))
        #expect(setup.providers["claude"]?.store == .envoy && setup.providers["gemini"]?.available == false)
        #expect(setup.sync.hosts.first?.pending == 2)
        #expect(HostDraft.validated([]) == [])
        #expect(HostDraft.validated([HostDraft(" example.invalid ")]) == ["example.invalid"])
        for invalid in ["", "-x", "a b", "a/b", "a\n", "a;"] {
            #expect(HostDraft.validated([HostDraft(invalid)]) == nil)
        }
        #expect(HostDraft.validated([HostDraft("a"), HostDraft("a")]) == nil)
        let account = try JSONDecoder().decode(UsageAccount.self, from: Data("""
        {"id":"a","label":"work","origin":"envoy","use_mode":"manual","removable":true}
        """.utf8))
        #expect(account.useMode == .manual && account.removable)
        let response = try JSONDecoder().decode(AccountManagementResponse.self, from: Data(#"{"ok":true,"archive":"a"}"#.utf8))
        #expect(response.archive == "a")
        let list = try JSONDecoder().decode(RemovedAccounts.self, from: Data("""
        {"removed":[{"archive":"a","provider":"codex","label":"team","removed_at":"2026-12-22T01:00:00Z"}]}
        """.utf8))
        #expect(list.removed.first?.provider == .codex)
        #expect(try fields(ManagementRequest.restoreAccount("a").body()) == ["archive": "a"])
        #expect(try fields(ManagementRequest.use("a", .manual).body()) == ["id": "a", "mode": "manual"])
        let hosts = ManagementRequest.hosts(["example.invalid"])
        #expect(hosts.route == "accounts/sync/hosts")
        #expect(try JSONDecoder().decode([String: [String]].self, from: hosts.body()) == ["hosts": ["example.invalid"]])
        let order = ManagementRequest.order(["b", "a"])
        #expect(order.route == "accounts/order")
        #expect(try JSONDecoder().decode([String: [String]].self, from: order.body()) == ["ids": ["b", "a"]])
    }

    @Test @MainActor func migratesProvidersOnlyOnce() throws {
        let suite = "UsageKitTests.Total." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("providers", forKey: "creditsDisplay")
        defaults.set(true, forKey: "accountsV2Migrated")
        let preferences = Preferences(defaults)
        preferences.migrate()
        #expect(preferences.creditsDisplay == .total)
        defaults.set("providers", forKey: "creditsDisplay")
        preferences.migrate()
        #expect(preferences.creditsDisplay == .providers)
    }
}
