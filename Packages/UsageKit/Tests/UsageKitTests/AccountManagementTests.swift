import Foundation
import Testing
@testable import UsageKit

@Suite struct AccountManagementTests {
    private func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test(arguments: ["a", "work", "Personal 2._-", String(repeating: "A", count: 24)])
    func validLabels(label: String) {
        #expect(AccountDraft.validLabel(label))
    }

    @Test(arguments: ["", String(repeating: "a", count: 25), "work!", "work/home", "é", "งาน", "work\n", "work\t"])
    func invalidLabels(label: String) {
        #expect(!AccountDraft.validLabel(label))
        var account = AccountDraft(provider: .claude)
        account.label = label
        #expect(account.validate()[.label] != nil)
        var credit = CreditProviderDraft()
        credit.label = label
        #expect(credit.validate()[.label] != nil)
    }

    @Test func claudeTokenValidationAndBody() throws {
        var draft = AccountDraft(provider: .claude)
        draft.label = "work"
        for token in ["", "sk-ant-api03-example", "sk-ant-oat01-", "sk-ant-oat01-example\n"] {
            draft.token = token
            #expect(draft.validate()[.token] != nil)
            #expect(throws: DraftValidationError.self) { try draft.jsonBody() }
        }
        draft.token = "sk-ant-oat01-example1234"
        draft.home = "/ignored"
        #expect(draft.validate().isEmpty)
        let body = try object(draft.jsonBody())
        #expect(Set(body.keys) == ["provider", "label", "token"])
        #expect(body["provider"] as? String == "claude")
        #expect(body["label"] as? String == "work")
        #expect(body["token"] as? String == draft.token)
        let error = draft.redactingToken(in: "Rejected " + draft.token)
        #expect(!error.contains(draft.token))
        #expect(error == "Rejected ••••1234")
    }

    @Test(arguments: [Provider.codex, .gemini])
    func homeProviderBodies(provider: Provider) throws {
        var draft = AccountDraft(provider: provider)
        draft.label = "personal"
        #expect(draft.validate()[.home] != nil)
        #expect(throws: DraftValidationError.self) { try draft.jsonBody() }
        draft.home = "/Users/example/.account home"
        draft.token = "must-not-be-sent"
        #expect(draft.validate().isEmpty)
        let body = try object(draft.jsonBody())
        #expect(Set(body.keys) == ["provider", "label", "home"])
        #expect(body["provider"] as? String == provider.rawValue)
        #expect(body["home"] as? String == draft.home)
    }

    @Test(arguments: ["-0.01", "100000.01", "nan", "inf", "-inf", "", "abc", "1,000"])
    func rejectsInvalidBalances(balance: String) throws {
        var draft = CreditProviderDraft()
        draft.label = "work"
        draft.balance = balance
        #expect(draft.validate()[.balance] != nil)
        #expect(throws: DraftValidationError.self) { try draft.jsonBody() }
    }

    @Test(arguments: ["0", "0.01", "100000", " 125.50 "])
    func acceptsBalanceBoundsAndSendsNumbers(balance: String) throws {
        var draft = CreditProviderDraft()
        draft.label = "personal"
        draft.balance = balance
        #expect(draft.validate().isEmpty)
        let body = try object(draft.jsonBody())
        #expect(body["balance"] as? Double == Double(balance.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    @Test func optionalCreditFieldsAndMonthlyRenewal() throws {
        var draft = CreditProviderDraft()
        draft.label = "team"
        draft.balance = "200"
        draft.consoleURL = ""
        draft.monthlyAmount = "invalid but off"
        var body = try object(draft.jsonBody())
        for key in ["org", "console_url", "expires", "renews_monthly"] { #expect(body[key] == nil) }
        draft.renewsMonthly = true
        #expect(draft.validate()[.monthlyAmount] != nil)
        draft.monthlyAmount = "100000.01"
        #expect(draft.validate()[.monthlyAmount] != nil)
        draft.monthlyAmount = "50"
        #expect(draft.validate()[.renewsMonthly] != nil)
        #expect(throws: DraftValidationError.self) { try draft.jsonBody() }
        draft.expires = CreditProviderDraft.defaultExpiry()
        draft.type = .anthropic
        draft.consoleURL = draft.type.consoleURL
        draft.org = "org-example"
        body = try object(draft.jsonBody())
        #expect(body["type"] as? String == "anthropic")
        #expect(body["org"] as? String == "org-example")
        #expect(body["console_url"] as? String == CreditProviderType.anthropic.consoleURL)
        #expect(body["renews_monthly"] as? Double == 50)
        draft.renewsMonthly = false
        #expect(try object(draft.jsonBody())["renews_monthly"] == nil)
    }

    @Test func consoleURLsRequireHTTPS() {
        var draft = CreditProviderDraft()
        draft.label = "work"
        draft.balance = "0"
        for value in ["http://example.com", "javascript:alert(1)", "https://", "not a url"] {
            draft.consoleURL = value
            #expect(draft.validate()[.consoleURL] != nil)
        }
        for type in CreditProviderType.allCases {
            draft.consoleURL = type.consoleURL
            #expect(draft.validate().isEmpty)
        }
    }

    @Test func expiryUsesBangkokCalendarDateAcrossYearBoundary() throws {
        let now = try #require(parseISO("2026-12-30T12:00:00Z"))
        var draft = CreditProviderDraft()
        draft.label = "work"
        draft.balance = "0"
        let january = try #require(parseISO("2026-12-31T18:30:00Z"))
        draft.expires = january
        #expect(try object(draft.jsonBody(now: now))["expires"] as? String == "2027-01-01")
        let december = try #require(parseISO("2026-12-31T16:30:00Z"))
        draft.expires = december
        #expect(try object(draft.jsonBody(now: now))["expires"] as? String == "2026-12-31")
    }

    @Test func accountMetadataDecodesWithDefaultsAndNewValues() throws {
        let response = try JSONDecoder().decode(AccountsResponse.self, from: Data("""
        {"fetched_at":0,"accounts":[
          {"id":"legacy","label":"work"},
          {"id":"nulls","label":"personal","removable":null,"origin":null},
          {"id":"app","label":"team","removable":true,"origin":"app"},
          {"id":"mac","label":"personal","removable":false,"origin":"this_mac"},
          {"id":"envoy","label":"work","removable":false,"origin":"envoy"}
        ]}
        """.utf8))
        for account in response.accounts.prefix(2) {
            #expect(!account.removable)
            #expect(account.origin == "envoy")
        }
        #expect(response.accounts[2].removable && response.accounts[2].origin == "app")
        #expect(!response.accounts[3].removable && response.accounts[3].origin == "this_mac")
        #expect(response.accounts[4].origin == "envoy")
    }

    @Test func creditMetadataDecodesOldNewAndNullFields() throws {
        let legacy = try JSONDecoder().decode(CreditsResponse.self, from: Data(#"{"providers":[{"id":"old","label":"work"}]}"#.utf8))
        #expect(legacy.archived == nil)
        #expect(legacy.providers[0].removable == nil && legacy.providers[0].spendSource == nil)
        let response = try JSONDecoder().decode(CreditsResponse.self, from: Data("""
        {"providers":[
          {"id":"a","label":"work","removable":true,"spend_source":"ledger"},
          {"id":"b","label":"personal","removable":false,"spend_source":"openai_costs"},
          {"id":"c","label":"team","spend_source":"manual"},
          {"id":"d","label":"work","removable":null,"spend_source":null}
        ],"archived":[{"id":"archived","label":"team","archived_at":"2026-12-01T00:00:00Z"}]}
        """.utf8))
        #expect(response.providers.map(\.spendSource) == [.ledger, .openAICosts, .manual, nil])
        #expect(response.providers.map(\.removable) == [true, false, nil, nil])
        #expect(response.archived?.first?.id == "archived")
        #expect(response.archived?.first?.archivedAt == "2026-12-01T00:00:00Z")
        var snapshot = CreditSnapshot()
        let now = Date()
        snapshot.receive(response, now: now)
        snapshot.receive(nil, now: now.addingTimeInterval(60))
        #expect(snapshot.archived.count == 1 && snapshot.updatedAt == now)
        snapshot.receive(legacy, now: now)
        #expect(snapshot.archived.isEmpty)
        let nulls = try JSONDecoder().decode(CreditsResponse.self, from: Data(#"{"providers":[],"archived":null}"#.utf8))
        #expect(nulls.archived == nil)
    }

    @Test func hiddenFilterPreservesOrderAndUsesFirstVisiblePrimaryFallback() {
        let accounts = [UsageAccount(id: "first", label: "work"),
                        UsageAccount(id: "selected", label: "team"),
                        UsageAccount(id: "mac", label: "personal", machineLogin: true)]
        let hidden = AccountVisibility(accounts: accounts, hiddenIDs: ["selected", "missing"], primaryID: "selected")
        #expect(hidden.visible.map(\.id) == ["first", "mac"])
        #expect(hidden.primary?.id == "first")
        #expect(AccountVisibility(accounts: accounts, hiddenIDs: [], primaryID: "selected").primary?.id == "selected")
        #expect(AccountVisibility(accounts: accounts, hiddenIDs: []).primary?.id == "mac")
        let all = AccountVisibility(accounts: accounts, hiddenIDs: Set(accounts.map(\.id)), primaryID: "selected")
        #expect(all.visible.isEmpty && all.primary == nil)
        #expect(AccountVisibility(accounts: [], hiddenIDs: []).primary == nil)
    }

    @Test @MainActor func hiddenPreferencesPersistAndProtectSelections() throws {
        let suite = "UsageKitTests.AccountManagement." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = Preferences(defaults)
        let accounts = [UsageAccount(id: "first", label: "work"),
                        UsageAccount(id: "mac", label: "personal", machineLogin: true),
                        UsageAccount(id: "other", label: "team")]
        preferences.makePrimary("mac", in: accounts)
        preferences.setSecondary("other", in: accounts)
        let menuState = preferences.accountMenuState
        preferences.setHidden(true, accountID: "mac", in: accounts)
        #expect(defaults.stringArray(forKey: "hiddenAccountIDs") == ["mac"])
        #expect(preferences.primaryID == "first" && preferences.primary(in: accounts)?.id == "first")
        #expect(preferences.accountMenuState != menuState)
        preferences.setHidden(true, accountID: "other", in: accounts)
        #expect(preferences.secondaryID == "none" && preferences.secondary(in: accounts) == nil)
        preferences.makePrimary("mac", in: accounts)
        preferences.setSecondary("other", in: accounts)
        #expect(preferences.primaryID == "first" && preferences.secondaryID == "none")
        defaults.set("all", forKey: "barAccounts")
        #expect(preferences.shown(in: accounts).map(\.id) == ["first"])
        preferences.setHidden(false, accountID: "mac", in: accounts)
        #expect(preferences.visibleAccounts(in: accounts).map(\.id) == ["first", "mac"])
        preferences.setHidden(true, creditID: "credit-work")
        #expect(defaults.stringArray(forKey: "hiddenCreditIDs") == ["credit-work"])
        preferences.setHidden(false, creditID: "credit-work")
        #expect(preferences.hiddenCreditIDs.isEmpty)
    }

    @Test func expiryMustBeAfterTodayInBangkok() throws {
        let now = try #require(parseISO("2026-12-31T16:30:00Z")) // 23:30 in Bangkok.
        var draft = CreditProviderDraft()
        draft.label = "work"
        draft.balance = "0"
        for date in ["2026-12-30T17:00:00Z", "2026-12-31T16:59:59Z"] {
            let expiry = try #require(parseISO(date))
            draft.expires = expiry
            #expect(draft.validate(now: now)[.expires] != nil)
            #expect(throws: DraftValidationError.self) { try draft.jsonBody(now: now) }
        }
        let tomorrow = try #require(parseISO("2026-12-31T17:00:00Z"))
        draft.expires = tomorrow // Tomorrow at 00:00.
        #expect(draft.validate(now: now).isEmpty)
        #expect(try object(draft.jsonBody(now: now))["expires"] as? String == "2027-01-01")
        let midnight = try #require(parseISO("2026-12-31T17:00:00Z"))
        #expect(draft.validate(now: midnight)[.expires] != nil)
    }

    @Test func expiryPickerBoundsAndDefaultUseBangkokCalendarDays() throws {
        let now = try #require(parseISO("2026-12-31T18:30:00Z")) // January 1 in Bangkok.
        #expect(CreditProviderDraft.minimumExpiry(now: now) == parseISO("2027-01-01T17:00:00Z"))
        #expect(CreditProviderDraft.defaultExpiry(now: now) == parseISO("2027-01-30T17:00:00Z"))
        #expect(CreditProviderDraft.expiryString(CreditProviderDraft.defaultExpiry(now: now)) == "2027-01-31")
        #expect(CreditProviderDraft.expiryTimeZone.identifier == "Asia/Bangkok")
    }

    @Test func monthlyRenewalRequiresAFutureExpiry() throws {
        let now = try #require(parseISO("2026-12-07T12:00:00Z"))
        var draft = CreditProviderDraft()
        draft.label = "work"
        draft.balance = "100"
        draft.renewsMonthly = true
        draft.monthlyAmount = "100"
        #expect(draft.validate(now: now)[.renewsMonthly] != nil)
        #expect(throws: DraftValidationError.self) { try draft.jsonBody(now: now) }
        draft.expires = now.addingTimeInterval(3600)
        #expect(draft.validate(now: now)[.expires] != nil)
        draft.expires = CreditProviderDraft.defaultExpiry(now: now)
        #expect(draft.validate(now: now).isEmpty)
        let body = try object(draft.jsonBody(now: now))
        #expect(body["renews_monthly"] as? Double == 100)
        #expect(body["expires"] as? String == "2027-01-06")
    }

    @Test func managementResponseAcceptsLegacyAndOptionalMovedMetadata() throws {
        for fields in [#"{"ok":true}"#, #"{"ok":true,"moved":null}"#, #"{"ok":true,"moved":42}"#] {
            let response = try JSONDecoder().decode(AccountManagementResponse.self, from: Data(fields.utf8))
            #expect(response.ok && response.moved == nil && response.error == nil)
        }
        let moved = try JSONDecoder().decode(AccountManagementResponse.self, from: Data(
            #"{"ok":true,"moved":"removed/work.token","extra":"ignored"}"#.utf8))
        #expect(moved.ok && moved.moved == "removed/work.token")
        let failure = try JSONDecoder().decode(AccountManagementResponse.self, from: Data(
            #"{"ok":false,"error":"work is used by envoy. Hide it on this Mac instead."}"#.utf8))
        #expect(!failure.ok && failure.error == "work is used by envoy. Hide it on this Mac instead.")
    }

    @Test @MainActor func removalClearsOnlyThatAccountsPreferences() throws {
        let suite = "UsageKitTests.AccountRemoval." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = Preferences(defaults)
        defaults.set(["removed", "other"], forKey: "hiddenAccountIDs")
        defaults.set(["removed": "WORK", "other": "TEAM"], forKey: "accountShortNames")
        defaults.set("removed", forKey: "primaryAccount")
        defaults.set("removed", forKey: "secondaryAccount")
        defaults.set(["credit-work"], forKey: "hiddenCreditIDs")
        preferences.removeAccount("removed")
        #expect(preferences.hiddenAccountIDs == ["other"])
        #expect(preferences.shortNames == ["other": "TEAM"])
        #expect(defaults.object(forKey: "primaryAccount") == nil)
        #expect(defaults.object(forKey: "secondaryAccount") == nil)
        #expect(preferences.hiddenCreditIDs == ["credit-work"])
        defaults.set("primary-other", forKey: "primaryAccount")
        defaults.set("secondary-other", forKey: "secondaryAccount")
        preferences.removeAccount("removed")
        #expect(preferences.primaryID == "primary-other")
        #expect(preferences.secondaryID == "secondary-other")
    }

}
