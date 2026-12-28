import Foundation

struct Connection: Codable, Equatable, Sendable {
    static let hosted = "https://navi.emmajsadams.com/api/mcp"
    /// What Navi calls the session of this app. Here and not with signing in, because the watch's complication has this file only.
    #if os(macOS)
    static let device = "mac"
    #else
    static let device = "iphone"
    #endif
    var url: URL
    var token: String
    /// True for a session from signing in with the account. Nothing for a token made on a computer, as phones used before.
    var signedIn: Bool?
    /// Cancels every token and session with this device's name. Each Navi has its own.
    var revokeCommand: String { "pnpm \(url.host() == URL(string: Self.hosted)?.host() ? "navi:hosted token prod" : "navi:token") revoke \(Connection.device)" }
    static func signOutMessage(_ connection: Connection?) -> String {
        #if os(macOS)
        let message = "This removes the saved tasks and reminders from this Mac, and anything typed but not saved. Your data in Navi stays."
        let made = "This Mac was connected with a token."
        #else
        let message = "This removes the saved tasks and reminders from this phone. Your data in Navi stays."
        let made = "This phone was paired with a code."
        #endif
        guard let connection, connection.signedIn != true else { return message }
        return message + " \(made) To cancel that too, run \(connection.revokeCommand) on your computer."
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

    #if os(macOS)
    private static let signedOut = "You're signed out of Navi. Sign in again."
    private static let notSignedIn = "Sign in to Navi first."
    #else
    private static let signedOut = "You're signed out of Navi. Sign in again on your iPhone." // the watch shows these too
    private static let notSignedIn = "Sign in to Navi on your iPhone first."
    #endif
    var errorDescription: String? {
        switch self {
        case .notConnected: Self.notSignedIn
        case .unreachable: "Can't reach Navi. Check your internet connection, then try again."
        case .unauthorized: Self.signedOut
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
