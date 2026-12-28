import CryptoKit
import XCTest
@testable import Navi

final class SignInTests: XCTestCase {
    private let secret = "navi_" + String(repeating: "a", count: 43)
    private let site = URL(string: "https://navi.test")!
    private func answering(_ reply: @escaping (URLRequest, [String: Any]) -> (Int, String)) -> URLSessionConfiguration {
        StubProtocol.reply = reply
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return configuration
    }
    private func items(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }
    private func problem(_ work: () async throws -> Void) async -> String {
        do { try await work(); return "nothing went wrong" } catch { return error.localizedDescription }
    }

    func testThePageGetsTheChallengeAndNeverTheProof() throws {
        let one = SignIn(site: site), two = SignIn(site: site), sent = items(one.page)
        XCTAssertTrue(one.page.absoluteString.hasPrefix("https://navi.test/api/session/start?"))
        XCTAssertEqual(Set(sent.keys), ["app", "state"])
        XCTAssertFalse(one.page.absoluteString.contains(one.verifier))
        let hash = Data(SHA256.hash(data: Data(one.verifier.utf8))).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(sent["app"], hash)
        for value in [one.verifier, one.state, hash] { XCTAssertNotNil(value.wholeMatch(of: /[A-Za-z0-9_-]{43}/), value) }
        XCTAssertEqual(Set([one.verifier, one.state, two.verifier, two.state]).count, 4)
        XCTAssertEqual(SignIn().page.host(), "navi.emmajsadams.com")
    }

    func testOnlyAnAnswerToThisSignInCounts() async throws {
        let signIn = SignIn(site: site)
        XCTAssertEqual(try signIn.code(from: URL(string: "navi://signed-in?code=a%2Bb&state=\(signIn.state)")!), "a+b")
        for bad in ["navi://signed-in?code=c", "navi://signed-in?code=c&state=\(SignIn(site: site).state)", "navi://other?code=c&state=\(signIn.state)", "https://signed-in?code=c&state=\(signIn.state)", "navi://signed-in?code=&state=\(signIn.state)", "navi://signed-in?state=\(signIn.state)", "navi://signed-in?problem=account"] {
            XCTAssertThrowsError(try signIn.code(from: URL(string: bad)!), bad)
        }
        let cancelled = await problem { _ = try signIn.code(from: URL(string: "navi://signed-in?problem=cancelled&state=\(signIn.state)")!) }
        XCTAssertEqual(cancelled, "Sign-in was cancelled.")
    }

    func testSwapsTheCodeForASession() async throws {
        let signIn = SignIn(site: site), secret = secret
        let configuration = answering { request, body in
            XCTAssertEqual(request.url?.absoluteString, "https://navi.test/api/session/app")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(body as? [String: String], ["code": "c", "verifier": signIn.verifier, "timeZone": TimeZone.current.identifier, "device": "iphone"])
            return (200, #"{"token":"\#(secret)","expiresAt":1}"#)
        }
        let connection = try await signIn.connection(code: "c", configuration: configuration)
        XCTAssertEqual(connection.url.absoluteString, "https://navi.test/api/mcp")
        XCTAssertEqual(connection.token, secret)
        XCTAssertEqual(connection.signedIn, true)
        XCTAssertEqual(try JSONDecoder().decode(Connection.self, from: JSONEncoder().encode(connection)), connection)
    }

    func testSaysWhatWentWrong() async {
        let signIn = SignIn(site: site)
        for (status, body, words) in [(403, #"{"problem":"account"}"#, "This account can't use Navi"), (400, #"{"problem":"expired"}"#, "took too long"), (502, #"{"problem":"service"}"#, "isn't answering"), (503, #"{"problem":"off"}"#, "turned off"), (504, "<html>", "isn't answering"), (404, "", "isn't answering"), (200, #"{"token":"short"}"#, "isn't answering")] {
            let configuration = answering { _, _ in (status, body) }
            let said = await problem { _ = try await signIn.connection(code: "c", configuration: configuration) }
            XCTAssertTrue(said.contains(words), "\(status): \(said)")
        }
    }

    func testSigningOutEndsTheSessionButNotAPairedToken() async {
        var connection = Connection(address: "https://navi.test/api/mcp", token: secret)!, calls = 0, status = 200
        let secret = secret
        let configuration = answering { request, _ in
            calls += 1
            XCTAssertEqual(request.url?.absoluteString, "https://navi.test/api/session/app")
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(secret)")
            return (status, "{}")
        }
        var ended = await SignIn.end(connection, configuration: configuration)
        XCTAssertTrue(ended); XCTAssertEqual(calls, 0, "A paired token is cancelled on the computer that made it")
        connection.signedIn = true
        ended = await SignIn.end(connection, configuration: configuration)
        XCTAssertTrue(ended); XCTAssertEqual(calls, 1)
        status = 502
        ended = await SignIn.end(connection, configuration: configuration)
        XCTAssertFalse(ended)
    }

    /// Saved by the versions that paired with a code.
    func testAPhonePairedBeforeKeepsWorking() throws {
        let saved = try JSONDecoder().decode(Connection.self, from: Data(#"{"url":"https:\/\/navi.emmajsadams.com\/api\/mcp","token":"\#(secret)"}"#.utf8))
        XCTAssertEqual(saved.token, secret)
        XCTAssertNil(saved.signedIn)
        XCTAssertTrue(Connection.signOutMessage(saved).contains("run pnpm navi:hosted token prod revoke iphone on your computer"))
        var session = saved
        session.signedIn = true
        for connection in [session, nil] { XCTAssertFalse(Connection.signOutMessage(connection).contains("on your computer")) }
    }

    private actor Ending: NaviAPI {
        var live = true
        func end() { live = false }
        func resume() { live = true }
        func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data {
            guard live else { throw NaviError.unauthorized }
            return try JSONEncoder().encode(TaskPage(tasks: [NaviTask(id: "a", title: "Rent")], truncated: false))
        }
    }
    @MainActor func testAnEndedSessionOffersSignInAndKeepsTheTasks() async {
        let api = Ending(), store = Store(api: api)
        await store.refresh()
        XCTAssertFalse(store.needsSignIn)
        await api.end()
        await store.refresh()
        XCTAssertTrue(store.needsSignIn)
        XCTAssertEqual(store.tasks.map(\.title), ["Rent"])
        XCTAssertEqual(store.syncProblem, NaviError.unauthorized.localizedDescription)
        await api.resume()
        await store.refresh()
        XCTAssertFalse(store.needsSignIn)
        await api.end()
        await store.refresh()
        await store.signOut()
        XCTAssertFalse(store.needsSignIn); XCTAssertFalse(store.isConnected); XCTAssertEqual(store.tasks, [])
    }
}
