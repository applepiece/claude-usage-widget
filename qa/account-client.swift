// Compile with UsageClient.swift and the tested UsageKit module. No AppKit startup or sockets.
import Foundation
import UsageKit

private final class AccountProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        precondition(url.host == "127.0.0.1" && url.port == 8737)
        precondition(request.value(forHTTPHeaderField: "X-Widget") == "1")
        let method = request.httpMethod!
        if method == "POST" {
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            precondition(request.httpBody != nil || request.httpBodyStream != nil)
            precondition(url.query == nil)
        }
        var status = 200
        let reply: String
        switch (method, url.path) {
        case ("GET", "/api/accounts/setup"):
            reply = #"{"providers":{"claude":{"available":true,"store":"app"}},"sync":{"hosts":[]}}"#
        case ("GET", "/api/accounts/removed"):
            reply = #"{"removed":[]}"#
        case ("POST", "/api/accounts/signin"):
            reply = #"{"ok":true,"signin":{"id":"a","provider":"claude","label":"work","state":"starting"}}"#
        case ("GET", "/api/accounts/signin"):
            precondition(url.query == "id=a")
            reply = #"{"signin":{"id":"a","provider":"claude","label":"work","state":"waiting"}}"#
        case ("POST", "/api/accounts/signin/code"), ("POST", "/api/accounts/signin/confirm"),
             ("POST", "/api/accounts/signin/cancel"), ("POST", "/api/accounts/restore"),
             ("POST", "/api/accounts/order"), ("POST", "/api/accounts/sync/hosts"):
            reply = #"{"ok":true}"#
        case ("POST", "/api/accounts/remove"):
            reply = #"{"ok":true,"archive":"example"}"#
        case ("POST", "/api/accounts/use"):
            status = 409
            reply = #"{"ok":false,"error":"Test conflict"}"#
        default: preconditionFailure("Unexpected account request")
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main enum CheckAccountClient {
    static func main() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AccountProtocol.self]
        let client = UsageClient(session: URLSession(configuration: configuration))
        defer { client.session.invalidateAndCancel() }
        let setup = try await client.setup()
        let removed = try await client.removed()
        precondition(setup.providers["claude"]?.available == true && removed.isEmpty)
        let start = try await client.signIn(.add(SignInDraft(provider: .claude, name: "work", store: .app)))
        let current = try await client.signIn(.poll("a"))
        precondition(start?.state == .starting && current?.state == .waiting)
        for action in [SignInRequest.code("a", "example"), .confirm("a"), .cancel("a")] {
            try await client.signIn(action)
        }
        for change in [ManagementRequest.removeAccount("a"), .restoreAccount("example"), .order(["a"]), .hosts([])] {
            guard case .success = await client.post(change) else { preconditionFailure("Expected success") }
        }
        guard case .failure("Test conflict") = await client.post(.use("a", .manual)) else {
            preconditionFailure("Missing conflict message")
        }
        print("12 account requests passed with URLProtocol fixtures, including the 409 response.")
    }
}
