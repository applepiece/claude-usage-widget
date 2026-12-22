import Foundation
import UsageKit
import os

// Only compile-time URL literals belong here. Dynamic URLs use URLComponents.
enum AppURLs {
    private static func literal(_ value: StaticString) -> URL {
        URL(string: value.description)!
    }
    static let sourceCode = literal("https://github.com/applepiece/claude-usage-widget")
    static let server = literal("http://127.0.0.1:8737")
    static let claudeSettings = literal("https://claude.ai/settings/usage")
    static let geminiSettings = literal("https://aistudio.google.com/usage")
    static let codexSettings = literal("https://chatgpt.com/codex/settings/usage")
}

struct UsageClient: Sendable {
    struct Ping: Decodable, Sendable { let version: String? }
    enum CreditAnchorResult: Sendable { case success, failure(String) }
    enum ManagementResult: Sendable { case success(CreditProvider?), failure(String) }
    private struct CreditAnchorResponse: Decodable { let ok: Bool; let error: String? }
    private static let logger = Logger(subsystem: "com.heng.claude-usage-widget", category: "HTTP")
    let session: URLSession

    init(session: URLSession = .shared) { self.session = session }

    func ping(timeout: TimeInterval = 0.25) async -> Ping? {
        var request = URLRequest(url: AppURLs.server.appendingPathComponent("api/ping"))
        request.timeoutInterval = timeout
        guard let (data, _) = try? await session.data(for: request) else { return nil }
        // Any HTTP answer means a process owns the port, even an older/malformed ping.
        return (try? JSONDecoder().decode(Ping.self, from: data)) ?? Ping(version: nil)
    }

    func accounts() async -> [UsageAccount]? {
        var request = URLRequest(url: AppURLs.server.appendingPathComponent("api/accounts"))
        request.timeoutInterval = 100
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(AccountsResponse.self, from: data).accounts
        } catch {
            Self.logger.error("Account refresh failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func credits() async -> CreditsResponse? {
        var request = URLRequest(url: AppURLs.server.appendingPathComponent("api/credits"))
        request.timeoutInterval = 100
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(CreditsResponse.self, from: data)
    }

    func post(_ route: String, account: String? = nil, timeout: TimeInterval = 100) async -> Bool {
        guard var components = URLComponents(url: AppURLs.server.appendingPathComponent("api/" + route),
                                             resolvingAgainstBaseURL: false) else { return false }
        if let account { components.queryItems = [URLQueryItem(name: "account", value: account)] }
        guard let url = components.url else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("1", forHTTPHeaderField: "X-Widget")
        guard let (_, response) = try? await session.data(for: request),
              let response = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(response.statusCode)
    }

    func post(_ update: CreditBalanceUpdate) async -> CreditAnchorResult {
        var request = URLRequest(url: AppURLs.server.appendingPathComponent("api/credits/anchor"))
        request.httpMethod = "POST"
        request.timeoutInterval = 100
        request.setValue("1", forHTTPHeaderField: "X-Widget")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONEncoder().encode(update)
            let (data, response) = try await session.data(for: request)
            let result = try? JSONDecoder().decode(CreditAnchorResponse.self, from: data)
            if (response as? HTTPURLResponse)?.statusCode == 200, result?.ok == true {
                return .success
            }
            return .failure(result?.error ?? String(localized: "Could not update the balance. Please try again."))
        } catch {
            Self.logger.error("Credit balance update failed: \(error.localizedDescription, privacy: .public)")
            return .failure(String(localized: "Could not reach the local usage server. Please try again."))
        }
    }

    func post(_ change: ManagementRequest) async -> ManagementResult {
        var request = URLRequest(url: AppURLs.server.appendingPathComponent("api/" + change.route))
        request.httpMethod = "POST"
        request.timeoutInterval = 100
        request.setValue("1", forHTTPHeaderField: "X-Widget")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try change.body()
            let (data, response) = try await session.data(for: request)
            let result = try? JSONDecoder().decode(AccountManagementResponse.self, from: data)
            if (response as? HTTPURLResponse)?.statusCode == 200, result?.ok == true { return .success(result?.provider) }
            var message = result?.error ?? String(localized: "Could not save this change. Please try again.")
            if case let .addAccount(draft) = change { message = draft.redactingToken(in: message) }
            return .failure(accountMessage(message))
        } catch is DraftValidationError {
            return .failure(String(localized: "Check the highlighted fields and try again."))
        } catch {
            // Neither the request nor server error is logged: either may contain a token.
            return .failure(String(localized: "Could not reach the local usage server. Please try again."))
        }
    }

    func refresh(accounts: [UsageAccount]) async {
        await withTaskGroup(of: Void.self) { group in
            for account in accounts {
                group.addTask { _ = await post("refresh", account: account.id) }
            }
        }
    }
}

extension UsageClient {
    struct AccountError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func setup() async throws -> AccountSetup {
        try await accountRequest("accounts/setup")
    }

    func removed() async throws -> [RemovedAccount] {
        let list: RemovedAccounts = try await accountRequest("accounts/removed")
        return list.removed
    }

    @discardableResult
    func signIn(_ action: SignInRequest) async throws -> SignIn? {
        let response: SignInResponse = try await accountRequest(action.route, query: action.query, body: action.body())
        guard response.ok != false, response.signin != nil || response.ok == true else {
            throw AccountError(message: response.error ?? String(localized: "Could not start sign-in. Try again."))
        }
        return response.signin
    }

    private func accountRequest<T: Decodable>(_ route: String, query: [URLQueryItem] = [],
                                               body: Data? = nil) async throws -> T {
        var url = AppURLs.server.appendingPathComponent("api/" + route)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("1", forHTTPHeaderField: "X-Widget")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        guard let (data, response) = try? await session.data(for: request) else {
            throw AccountError(message: String(localized: "Could not reach the local usage server. Please try again."))
        }
        if (response as? HTTPURLResponse)?.statusCode == 200,
           let result = try? JSONDecoder().decode(T.self, from: data) { return result }
        let message = try? JSONDecoder().decode(SignInResponse.self, from: data).error
        throw AccountError(message: message.map(accountMessage) ?? String(localized: "Could not load account details. Try again."))
    }
}

// Keep the server's explanation for failures this build hasn't seen before.
func accountMessage(_ message: String) -> String {
    // The server speaks English. The string catalog holds friendlier and Thai versions.
    Bundle.main.localizedString(forKey: message, value: message, table: nil)
}
