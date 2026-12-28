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

    /// Only in a simulator: this uses the app's real Keychain item, which on a phone is someone's sign-in.
    @MainActor private func withSavedSession(_ work: (Store) async throws -> Void) async throws {
        #if targetEnvironment(simulator)
        let before = Keychain.load()
        defer { _ = Keychain.clear(); if let before { try? Keychain.save(before) } }
        var saved = Connection(address: Connection.hosted, token: secret)!
        saved.signedIn = true
        try Keychain.save(saved)
        try await work(Store(network: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubProtocol.self]
            return configuration
        }))
        #else
        throw XCTSkip("Uses the Keychain")
        #endif
    }
    @MainActor func testSigningOutTellsNaviAndSaysSoIfItCannot() async throws {
        for (status, says) in [(200, nil), (502, SignIn.leftOpen)] {
            try await withSavedSession { store in
                var asked: [String] = []
                _ = answering { request, _ in asked.append(request.httpMethod! + request.url!.path()); return (status, "{}") }
                XCTAssertTrue(store.isConnected)
                await store.signOut()
                XCTAssertEqual(asked, ["DELETE/api/session/app"])
                XCTAssertEqual(store.failure, says)
                XCTAssertFalse(store.isConnected)
                XCTAssertNil(Keychain.load())
            }
        }
    }
    /// Otherwise nobody would have the session, but it would still work.
    @MainActor func testASessionThatCannotLoadTasksIsEnded() async throws {
        try await withSavedSession { store in
            var asked: [String] = []
            let fresh = "navi_" + String(repeating: "b", count: 43)
            _ = answering { request, _ in
                asked.append(request.httpMethod! + request.url!.path())
                if request.httpMethod == "DELETE" { XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(fresh)") }
                return request.url!.path() == "/api/mcp" ? (502, "") : (200, #"{"token":"\#(fresh)"}"#)
            }
            let said = await problem {
                try await store.signIn { page in
                    URL(string: "navi://signed-in?code=c&state=\(URLComponents(url: page, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "state" }!.value!)")!
                }
            }
            XCTAssertEqual(said, NaviError.unreachable.localizedDescription)
            XCTAssertEqual(asked, ["POST/api/session/app", "POST/api/mcp", "DELETE/api/session/app"])
            XCTAssertEqual(store.connection?.token, secret, "The connection from before is kept")
        }
    }

    /// The list stays on screen when a session ends, so nothing else would load it again.
    @MainActor func testSigningInAgainBringsTheNotesBack() async throws {
        try await withSavedSession { store in
            defer { store.disconnect() }
            _ = answering { request, body in
                guard request.url!.path() == "/api/mcp" else { return (200, #"{"token":"navi_\#(String(repeating: "b", count: 43))"}"#) }
                let tool = (body["params"] as? [String: Any])?["name"] as? String
                let answer = tool == "find_notes" ? #"{"notes":[{"id":"n","title":"Paint","folder":"","preview":"","updatedAt":"2026-03-10T09:00:00.000Z","version":1}],"total":1}"# : #"{"tasks":[],"truncated":false}"#
                let text = String(decoding: try! JSONEncoder().encode(answer), as: UTF8.self)
                return (200, #"{"jsonrpc":"2.0","id":1,"result":{"isError":false,"content":[{"type":"text","text":\#(text)}]}}"#)
            }
            await store.loadNotes()
            XCTAssertEqual(store.notes.map(\.title), ["Paint"])
            StubProtocol.slow = ["/api/app"]
            defer { StubProtocol.slow = [] }
            let signIn = Task {
                try await store.signIn { page in
                    URL(string: "navi://signed-in?code=c&state=\(URLComponents(url: page, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "state" }!.value!)")!
                }
            }
            while store.connection?.token == secret { await Task.yield() }
            while store.notes.isEmpty, store.memoriesProblem == nil {
                XCTAssertFalse(store.notesLoaded, "it isn't known yet that there are none")
                XCTAssertEqual(store.notesTotal, 0, "or the list says it shows 0 of them")
                await Task.yield()
            }
            XCTAssertEqual(store.notes.map(\.title), ["Paint"], "notes don't wait for a slow answer about memory")
            XCTAssertTrue(store.notesLoaded)
            try await signIn.value
            XCTAssertEqual(store.notes.map(\.title), ["Paint"])
            XCTAssertNil(store.notesProblem)
        }
    }

    /// Answers the first request only when told to, as a slow network would.
    private actor Slow: NaviAPI {
        private var waiting: CheckedContinuation<Void, Never>?
        var isWaiting: Bool { waiting != nil }
        func finish() { waiting?.resume(); waiting = nil }
        func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data {
            await withCheckedContinuation { waiting = $0 }
            throw NaviError.unauthorized
        }
    }
    @MainActor func testAnAnswerForTheOldSessionDoesNotEndTheNewOne() async {
        let api = Slow(), store = Store(api: api)
        let old = Task { await store.refresh() }
        while !(await api.isWaiting) { await Task.yield() }
        await store.signOut()
        let new = Task { try await store.signIn { $0 } } // sample data
        while !store.isConnected { await Task.yield() }
        await api.finish()
        await old.value
        _ = await new.result
        XCTAssertFalse(store.needsSignIn)
        XCTAssertNil(store.syncProblem)
        XCTAssertFalse(store.tasks.isEmpty)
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

    /// Only memory was asked for, as when its screen opens.
    private struct NoMemories: NaviAPI {
        func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Data { try JSONEncoder().encode(TaskPage(tasks: [], truncated: false)) }
        func app(_ name: String, _ arguments: [String: JSONValue]) async throws -> Data { throw NaviError.unauthorized }
    }
    @MainActor func testMemoryAlsoNoticesThatTheSessionEnded() async {
        let store = Store(api: NoMemories())
        await store.loadMemories()
        XCTAssertTrue(store.needsSignIn)
        XCTAssertEqual(store.syncProblem, NaviError.unauthorized.localizedDescription)
        XCTAssertEqual(store.memoriesProblem, NaviError.unauthorized.localizedDescription)
    }
}
