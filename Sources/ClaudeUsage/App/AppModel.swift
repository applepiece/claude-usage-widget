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
    @ObservationIgnored var accountChanged: () -> Void = {}
    @ObservationIgnored let accountClient = UsageClient(session: URLSession(configuration: .ephemeral))
    @ObservationIgnored var managementAction: (ManagementRequest) async -> UsageClient.ManagementResult = { _ in
        .failure(String(localized: "Could not reach the local usage server. Please try again."))
    }
    @ObservationIgnored var shortNameWindowAction: (NSWindow) -> Void = { _ in }
    @ObservationIgnored var signOutAction: () -> Void = {}

    var setup: AccountSetup?
    var removed: [RemovedAccount] = []
    var setupError: String?
    var removal: UsageAccount?
    var hosts: [SyncHost] { setup?.sync.hosts ?? [] }
    var accountOrder: AccountOrder { AccountOrder(accounts, hidden: preferences.hiddenAccountIDs) }
    private var loadRevision = 0

    func loadAccountDetails() async {
        guard !isQA else { return }
        loadRevision += 1
        let revision = loadRevision
        do {
            let fresh = try await accountClient.setup()
            guard revision == loadRevision else { return }
            setup = fresh
            let archives = try await accountClient.removed()
            guard revision == loadRevision else { return }
            removed = archives
            setupError = nil
        } catch {
            if revision == loadRevision && !Task.isCancelled { setupError = error.localizedDescription }
        }
    }

    func signInAgain(_ account: UsageAccount) {
        accountSheet = account.origin == "this_mac" && account.provider == .claude ? .thisMac : .repair(account)
    }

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

    func save(_ change: ManagementRequest) async -> String? {
        if !isQA, case let .failure(message) = await managementAction(change) { return message }
        switch change {
        case let .use(id, mode):
            if let index = accounts.firstIndex(where: { $0.id == id }) { accounts[index].useMode = mode }
        case let .order(ids):
            let positions = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
            accounts.sort { positions[$0.id, default: .max] < positions[$1.id, default: .max] }
        case let .removeAccount(id):
            preferences.removeAccount(id)
            accounts.removeAll { $0.id == id }
            if shortNameAccountID == id { shortNameAccountID = nil }
            preferencesRevision += 1
        default: break
        }
        await loadAccountDetails()
        return nil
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
    func signIn() { accountSheet = .thisMac }
    func signOut() { signOutAction() }
}
