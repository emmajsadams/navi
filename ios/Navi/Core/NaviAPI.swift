import Foundation

struct Connection: Codable, Equatable, Sendable {
    /// Filled in when connecting by hand. Pairing brings its own address, so a Navi running elsewhere works too.
    static let hosted = "https://navi.emmajsadams.com/api/mcp"
    var url: URL
    var token: String
    /// Cancels a phone paired as "iphone", as the setup steps say. Each Navi has its own tokens.
    var revokeCommand: String { url.host() == URL(string: Self.hosted)?.host() ? "pnpm navi:hosted token prod revoke iphone" : "pnpm navi:token revoke iphone" }
    static func disconnectMessage(_ connection: Connection?) -> String {
        let message = "This removes the saved tasks, reminders and access token from this phone. Your data in Navi stays."
        guard let connection else { return message }
        return message + " To cancel the token itself, run \(connection.revokeCommand) on your computer."
    }

    /// Reads the link in the QR code from `pnpm navi:hosted token prod pair <name>`.
    init?(link: URL) {
        guard link.scheme == "navi", link.host() == "connect",
              let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        self.init(address: items.first { $0.name == "url" }?.value ?? "", token: items.first { $0.name == "token" }?.value ?? "")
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
    case notConnected, unreachable, unauthorized, conflict, noMemory, rejected(String), unexpected(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: "Connect to Navi in Settings first."
        case .unreachable: "Can't reach Navi. Check your internet connection, and Tailscale if you use it, then try again."
        case .unauthorized: "This device's access was revoked or is wrong. Pair it again in Settings."
        case .conflict: "This was changed somewhere else, so nothing was saved. You're now seeing the latest version. Try again."
        case .noMemory: "This Navi doesn't have memory yet. Update Navi where it runs, then try again."
        case .rejected(let message): message
        case .unexpected(let detail): "Navi gave an unexpected answer (\(detail))."
        }
    }
}

protocol NaviAPI: Sendable {
    /// Calls one MCP tool and returns the JSON it answered with.
    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data
    /// Calls something only Navi's own apps may do, such as keeping a memory. No MCP tool can, so an AI can't approve what it suggested.
    func app(_ name: String, _ arguments: [String: JSONValue]) async throws -> Data
}

extension NaviAPI {
    func app(_ name: String, _ arguments: [String: JSONValue]) async throws -> Data { throw NaviError.noMemory }
    func memories() async throws -> Memories {
        let data = try await app("memories", [:])
        do { return try JSONDecoder().decode(Memories.self, from: data) } catch { throw NaviError.unexpected("memories") }
    }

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

/// Talks to the same MCP endpoint as every other client, and to the apps' own address for memory.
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

    private struct AppRequest: Encodable { var fn: String; var args: [String: JSONValue] }
    private struct AppResponse: Decodable { var value: JSONValue?; var error: String? }

    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data {
        let (data, status) = try await send(Request(params: .init(name: tool, arguments: arguments)), to: connection.url)
        guard let answer = try? JSONDecoder().decode(Response.self, from: data) else { throw NaviError.unexpected("status \(status)") }
        if let error = answer.error { throw NaviError.rejected(error.message) }
        guard let result = answer.result, let text = result.content.first?.text else { throw NaviError.unexpected("status \(status)") }
        if result.isError == true { throw Self.failure(text) }
        return Data(text.utf8)
    }
    func app(_ name: String, _ arguments: [String: JSONValue]) async throws -> Data {
        // Without a web app in front, the database answers this itself, at a shorter path.
        let path = connection.url.host()?.hasSuffix(".convex.site") == true ? "/app" : "/api/app"
        let (data, status) = try await send(AppRequest(fn: name, args: arguments), to: URL(string: path, relativeTo: connection.url)!.absoluteURL)
        guard let answer = try? JSONDecoder().decode(AppResponse.self, from: data) else { throw status == 404 ? NaviError.noMemory : .unexpected("status \(status)") }
        if answer.error == "Unknown function" { throw NaviError.noMemory } // a database from before memory
        if let error = answer.error { throw Self.failure(error) }
        guard status == 200, let value = answer.value else { throw NaviError.unexpected("status \(status)") }
        return try JSONEncoder().encode(value)
    }
    private static func failure(_ text: String) -> NaviError { text.hasPrefix("Conflict:") ? .conflict : .rejected(text) }

    private func send(_ body: some Encodable, to url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request, delegate: self) }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw NaviError.unreachable }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw NaviError.unauthorized }
        if status >= 502 { throw NaviError.unreachable }
        return (data, status)
    }

    /// Never follow a redirect: it could carry the token to another server.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}
