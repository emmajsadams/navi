import Foundation

struct Connection: Codable, Equatable, Sendable {
    static let hosted = "https://navi.emmajsadams.com/api/mcp"
    var url: URL
    var token: String
    /// True for a session from signing in with the account. Nothing for a token made on a computer, as phones used before.
    var signedIn: Bool?
    /// Cancels every token and session named "iphone". Each Navi has its own.
    var revokeCommand: String { url.host() == URL(string: Self.hosted)?.host() ? "pnpm navi:hosted token prod revoke iphone" : "pnpm navi:token revoke iphone" }
    static func signOutMessage(_ connection: Connection?) -> String {
        let message = "This removes the saved tasks and reminders from this phone. Your data in Navi stays."
        guard let connection, connection.signedIn != true else { return message }
        return message + " This phone was paired with a code. To cancel that too, run \(connection.revokeCommand) on your computer."
    }

    init?(address: String, token: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines), token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        // HTTPS only: the token gives full access to everything in Navi.
        guard let url = URL(string: address), url.scheme == "https", url.host() != nil, url.user() == nil,
              token.wholeMatch(of: /navi_[A-Za-z0-9_-]{43}/) != nil else { return nil }
        self.url = url
        self.token = token
    }
}

enum NaviError: LocalizedError, Equatable {
    case notConnected, unreachable, unauthorized, conflict, rejected(String), unexpected(String)

    #if os(macOS)
    private static let signedOut = "This device's access was revoked or is wrong. Pair it again in Settings."
    private static let notSignedIn = "Connect to Navi in Settings first."
    #else
    private static let signedOut = "You're signed out of Navi. Sign in again on your iPhone." // the watch shows these too
    private static let notSignedIn = "Sign in to Navi on your iPhone first."
    #endif
    var errorDescription: String? {
        switch self {
        case .notConnected: Self.notSignedIn
        case .unreachable: "Can't reach Navi. Check your internet connection, and Tailscale if you use it, then try again."
        case .unauthorized: Self.signedOut
        case .conflict: "This was changed somewhere else, so nothing was saved. You're now seeing the latest version. Try again."
        case .rejected(let message): message
        case .unexpected(let detail): "Navi gave an unexpected answer (\(detail))."
        }
    }
}

protocol NaviAPI: Sendable {
    /// Calls one MCP tool and returns the JSON it answered with.
    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data
}

extension NaviAPI {
    func call<T: Decodable>(_ tool: String, _ arguments: [String: JSONValue] = [:], as type: T.Type) async throws -> T {
        let data = try await call(tool, arguments)
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw NaviError.unexpected("\(tool) result") }
    }

    /// Every open task, page by page. Pages overlap by one task: if that task is not where it was, the list moved while
    /// it was being read and something may have been skipped, so start again.
    func openTasks() async throws -> [NaviTask] {
        attempts: for _ in 0..<4 {
            var found: [NaviTask] = []
            while true {
                let page = try await call("find_tasks", ["limit": .int(200), "offset": .int(max(0, found.count - 1))], as: TaskPage.self)
                if let last = found.last {
                    guard page.tasks.first?.id == last.id else { continue attempts }
                    found.removeLast()
                }
                let before = found.count
                found += page.tasks
                guard Set(found.map(\.id)).count == found.count, !page.truncated || found.count > before + 1 else { continue attempts }
                if !page.truncated { return found }
            }
        }
        throw NaviError.unexpected("tasks kept changing while loading")
    }
}

/// Talks to the same MCP endpoint as every other client, so the phone needs no API of its own.
final class LiveAPI: NSObject, NaviAPI, URLSessionTaskDelegate {
    private let connection: Connection
    private let session: URLSession

    init(_ connection: Connection, configuration: URLSessionConfiguration = .ephemeral) {
        self.connection = connection
        configuration.timeoutIntervalForRequest = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    private struct Request: Encodable {
        struct Params: Encodable { var name: String; var arguments: [String: JSONValue] }
        var jsonrpc = "2.0", id = 1, method = "tools/call"
        var params: Params
    }
    private struct Response: Decodable {
        struct Result: Decodable { struct Content: Decodable { var text: String? }; var content: [Content]; var isError: Bool? }
        struct Failure: Decodable { var message: String }
        var result: Result?
        var error: Failure?
    }

    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data {
        var request = URLRequest(url: connection.url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(Request(params: .init(name: tool, arguments: arguments)))
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request, delegate: self) }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw NaviError.unreachable }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw NaviError.unauthorized }
        if status >= 502 { throw NaviError.unreachable }
        guard let answer = try? JSONDecoder().decode(Response.self, from: data) else { throw NaviError.unexpected("status \(status)") }
        if let error = answer.error { throw NaviError.rejected(error.message) }
        guard let result = answer.result, let text = result.content.first?.text else { throw NaviError.unexpected("status \(status)") }
        if result.isError == true { throw text.hasPrefix("Conflict:") ? NaviError.conflict : NaviError.rejected(text) }
        return Data(text.utf8)
    }

    /// Never follow a redirect: it could carry the token to another server.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}
