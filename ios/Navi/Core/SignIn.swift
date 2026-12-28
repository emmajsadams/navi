import CryptoKit
import Foundation

/// Signing in with the same account as the website, on the website's own page in Apple's sign-in sheet.
/// This keeps a proof that never leaves the app until the end. The page only hands back a code, which is worth nothing without it.
struct SignIn: Sendable {
    /// What the page answers to: `navi://signed-in?code=…&state=…`. Only the sheet hears it, so the app does not register it.
    static let scheme = "navi"
    #if os(macOS)
    static let device = "mac"
    #else
    static let device = "iphone"
    #endif
    let site: URL
    let verifier = random(), state = random()

    init(site: URL = URL(string: "/", relativeTo: URL(string: Connection.hosted)!)!.absoluteURL) { self.site = site }

    /// The page to open.
    var page: URL {
        let challenge = Self.text(Data(SHA256.hash(data: Data(verifier.utf8))))
        return site.appending(path: "api/session/start").appending(queryItems: [URLQueryItem(name: "app", value: challenge), URLQueryItem(name: "state", value: state)])
    }

    /// The code in the page's answer. An answer to some other sign-in is refused.
    func code(from answer: URL) throws -> String {
        let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard answer.scheme == Self.scheme, answer.host() == "signed-in", item("state") == state else { throw Self.failure("expired") }
        guard let code = item("code"), !code.isEmpty else { throw Self.failure(item("problem")) }
        return code
    }

    /// Swaps the code for this device's own session.
    func connection(code: String, configuration: URLSessionConfiguration = .ephemeral) async throws -> Connection {
        struct Answer: Decodable { var token: String?; var problem: String? }
        var request = Self.request("POST", site)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["code": code, "verifier": verifier, "timeZone": TimeZone.current.identifier, "device": Self.device])
        let (data, _) = try await Self.send(request, configuration)
        let answer = try? JSONDecoder().decode(Answer.self, from: data)
        guard var connection = Connection(address: site.appending(path: "api/mcp").absoluteString, token: answer?.token ?? "") else { throw Self.failure(answer?.problem) }
        connection.signedIn = true
        return connection
    }

    /// Ends the session, so its token stops working. False if Navi couldn't be told. A token from pairing can be in use elsewhere, so it is left alone.
    static func end(_ connection: Connection, configuration: URLSessionConfiguration = .ephemeral) async -> Bool {
        guard connection.signedIn == true else { return true }
        var request = request("DELETE", connection.url)
        request.timeoutInterval = 10
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        return (try? await send(request, configuration))?.1 == 200
    }
    static let leftOpen = "You're signed out here, but Navi couldn't be reached to end the session. It ends by itself after 90 days. To end it now, run pnpm navi:hosted token prod revoke \(device) on your computer."

    static let cancelled = NaviError.rejected("Sign-in was cancelled.")
    private static func failure(_ problem: String?) -> NaviError {
        switch problem {
        case "cancelled": cancelled
        case "account": .rejected("This account can't use Navi. Sign in with the one you use on the website.")
        case "expired": .rejected("That sign-in took too long or was already used. Try again.")
        case "off": .rejected("Signing in is turned off on this Navi.")
        default: .rejected("The sign-in service isn't answering. Try again in a minute.")
        }
    }

    private static func request(_ method: String, _ site: URL) -> URLRequest {
        var request = URLRequest(url: URL(string: "/api/session/app", relativeTo: site)!.absoluteURL, timeoutInterval: 45) // the website asks two other services
        request.httpMethod = method
        return request
    }
    private static func send(_ request: URLRequest, _ configuration: URLSessionConfiguration) async throws -> (Data, Int) {
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request, delegate: NoRedirects())
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw NaviError.rejected("Can't reach Navi. Check your internet connection, then try again.") }
    }
    private static func random() -> String { text(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }
    private static func text(_ data: Data) -> String { data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }
}

/// A redirect could carry the proof or the token to another server.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}
