import Cocoa
import Observation
import UsageKit

@MainActor @Observable
final class AppModel {
    let claudeApps: ClaudeAppsModel
    var accounts: [UsageAccount] = []
    var creditSnapshot = CreditSnapshot()
    var credits: [CreditProvider] {
        _ = preferencesRevision
        return creditSnapshot.providers.filter { !preferences.hiddenCreditIDs.contains($0.id) }
    }
    var visibleAccounts: [UsageAccount] {
        _ = preferencesRevision
        return preferences.visibleAccounts(in: accounts)
    }
    var hiddenAccounts: [UsageAccount] {
        _ = preferencesRevision
        return accounts.filter { preferences.hiddenAccountIDs.contains($0.id) }
    }
    var hiddenCredits: [CreditProvider] {
        _ = preferencesRevision
        return creditSnapshot.providers.filter { preferences.hiddenCreditIDs.contains($0.id) }
    }
    var accountSheet: AccountSheet?
    var removingCredit: CreditProvider?
    var qaShowHiddenAccounts = false
    var qaSelectedAccountID: String?
    var qaAdminKeyIDs: Set<String> = []
    var adminKeyRevision = 0
    @ObservationIgnored private let adminKeys: AdminKeyStore?
    @ObservationIgnored var updateBalanceAction: (CreditProvider) -> Void = { _ in }

    var shortNameAccountID: String?
    var creditsUpdatedAt: Date? { creditSnapshot.updatedAt }
    var refreshing = false
    var lastUpdate: Date?
    var widgetVisible = false
    var preferencesRevision = 0
    @ObservationIgnored let preferences: Preferences
    @ObservationIgnored let isQA: Bool
    @ObservationIgnored var widgetAction: (Bool) -> Void = { _ in }
    @ObservationIgnored var refreshAction: () -> Void = {}
    @ObservationIgnored var signInAction: () -> Void = {}
    @ObservationIgnored var managementAction: (UsageClient.ManagementRequest) async -> UsageClient.ManagementResult = { _ in
        .failure(String(localized: "Could not reach the local usage server. Please try again."))
    }
    @ObservationIgnored var shortNameWindowAction: (NSWindow) -> Void = { _ in }
    @ObservationIgnored var signOutAction: () -> Void = {}

    init(preferences: Preferences, isQA: Bool) {
        self.adminKeys = isQA ? nil : AdminKeyStore(directory: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".secrets/api-credits"))
        self.preferences = preferences
        self.isQA = isQA
        self.claudeApps = ClaudeAppsModel(isQA: isQA, defaults: preferences.defaults)
    }

    var primary: UsageAccount? {
        _ = preferencesRevision
        return preferences.primary(in: accounts)
    }
    var secondary: UsageAccount? {
        _ = preferencesRevision
        return preferences.secondary(in: accounts)
    }
    var machineLogin: UsageAccount? { accounts.first { $0.machineLogin && !$0.isBridgeAccount } }

    var shortNames: [String: String] {
        _ = preferencesRevision
        return preferences.effectiveShortNames(in: accounts)
    }

    var barSlots: [UsageMetric] {
        _ = preferencesRevision
        return preferences.barSlots
    }

    func addBar(_ metric: UsageMetric) {
        preferences.add(metric)
        preferencesRevision += 1
    }

    func removeBar(at index: Int) {
        preferences.remove(at: index)
        preferencesRevision += 1
    }

    func moveBar(from source: Int, to destination: Int) {
        preferences.move(from: source, to: destination)
        preferencesRevision += 1
    }

    func moveBars(fromOffsets source: IndexSet, toOffset destination: Int) {
        preferences.move(fromOffsets: source, toOffset: destination)
        preferencesRevision += 1
    }

    func customShortName(for id: String) -> String {
        _ = preferencesRevision
        return preferences.shortNames[id] ?? ""
    }

    func setShortName(_ value: String, for id: String) {
        preferences.setShortName(value, for: id)
        preferencesRevision += 1
    }

    func makePrimary(_ id: String) {
        preferences.makePrimary(id, in: accounts)
        preferencesRevision += 1
    }

    func setSecondary(_ id: String) {
        preferences.setSecondary(id, in: accounts)
        preferencesRevision += 1
    }

    func setHidden(_ hidden: Bool, accountID: String) {
        preferences.setHidden(hidden, accountID: accountID, in: accounts)
        preferencesRevision += 1
    }

    func setHidden(_ hidden: Bool, creditID: String) {
        preferences.setHidden(hidden, creditID: creditID)
        preferencesRevision += 1
    }

    func save(_ change: UsageClient.ManagementRequest) async -> String? {
        guard !isQA else { return nil }
        let error: String?
        switch await managementAction(change) {
        case .success: error = nil
        case let .failure(message): error = message
        }
        if error == nil, case let .removeAccount(id) = change {
            preferences.removeAccount(id)
            accounts.removeAll { $0.id == id }
            if shortNameAccountID == id { shortNameAccountID = nil }
            preferencesRevision += 1
        }
        return error
    }

    func createCredit(_ draft: CreditProviderDraft) async -> UsageClient.ManagementResult {
        guard !isQA else { return .success(CreditSamples.providers().last) }
        let result = await managementAction(.addCredit(draft))
        if case let .success(provider?) = result {
            creditSnapshot.providers.removeAll { $0.id == provider.id }
            creditSnapshot.providers.append(provider)
        }
        return result
    }

    func hasAdminKey(for provider: CreditProvider) -> Bool {
        if isQA { return qaAdminKeyIDs.contains(provider.id) }
        _ = adminKeyRevision
        guard let ledger = provider.ledgerAccount, let adminKeys else { return false }
        return adminKeys.contains(ledgerAccount: ledger)
    }

    func setAdminKey(_ key: String, for provider: CreditProvider) throws {
        guard !isQA else { return }
        guard let ledger = provider.ledgerAccount, let adminKeys else { throw AdminKeyError.invalidAccount }
        try adminKeys.set(key, ledgerAccount: ledger)
        adminKeyRevision += 1
        refreshNow()
    }

    func removeAdminKey(for provider: CreditProvider) throws {
        guard !isQA else { return }
        guard let ledger = provider.ledgerAccount, let adminKeys else { throw AdminKeyError.invalidAccount }
        try adminKeys.remove(ledgerAccount: ledger)
        adminKeyRevision += 1
        refreshNow()
    }

    func updateBalance(_ provider: CreditProvider) { updateBalanceAction(provider) }

    func setWidgetVisible(_ visible: Bool) { widgetAction(visible) }
    func refreshNow() { refreshAction() }
    func signIn() { signInAction() }
    func signOut() { signOutAction() }
}
