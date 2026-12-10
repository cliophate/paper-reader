import Foundation
import XCTest
@testable import Paper

final class PaperTests: XCTestCase {
    func testStatusWithLoginOffUsesNoToken() throws {
        XCTAssertEqual(try status(enabled: false).signInMode(), .tokenless)
        XCTAssertEqual(try status(enabled: false, bearer: false, pkce: false).signInMode(), .tokenless)
    }

    func testStatusWithLoginOnAndPKCEUsesDeviceFlow() throws {
        XCTAssertEqual(try status(enabled: true).signInMode(), .deviceFlow)
    }

    func testStatusWithLoginOnRequiresPKCEAndBearerTokens() throws {
        for server in [status(enabled: true, pkce: false), status(enabled: true, pkce: nil), status(enabled: true, bearer: false)] {
            XCTAssertThrowsError(try server.signInMode()) { error in
                guard case PaperError.incompatibleServer = error else { return XCTFail("Unexpected error: \(error)") }
            }
        }
    }

    func testStatusRejectsOtherAPIVersions() throws {
        XCTAssertThrowsError(try status(version: 2, enabled: false).signInMode()) { error in
            guard case PaperError.incompatibleServer = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testPKCEChallengeFromRFC7636() throws {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(DeviceSignIn.challenge(for: verifier), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let generated = try DeviceSignIn.randomString()
        XCTAssertEqual(generated.count, 43)
        XCTAssertNotNil(generated.wholeMatch(of: /[A-Za-z0-9_-]+/))
        XCTAssertNotEqual(generated, try DeviceSignIn.randomString())
    }

    func testAuthorizationURLStaysOnServerOrigin() throws {
        let server = try PaperServer("  https://paper.example.org:8443  ")
        let expected = "https://paper.example.org:8443/authorize?request=a%2Bb"
        XCTAssertEqual(try server.authorizationURL("/authorize?request=a%2Bb").absoluteString, expected)
        XCTAssertEqual(try server.authorizationURL("authorize?request=a%2Bb").absoluteString, expected)
        XCTAssertThrowsError(try server.authorizationURL("//elsewhere.example.org/authorize"))
        XCTAssertThrowsError(try server.authorizationURL("https://elsewhere.example.org/authorize"))
        XCTAssertThrowsError(try server.authorizationURL("/login?returnTo=%2Fauthorize"))
        XCTAssertThrowsError(try PaperServer("https://paper.example.org/settings"))
        XCTAssertThrowsError(try PaperServer("https://owner@paper.example.org"))
    }

    func testEntryQueryPreservesPlusCharacters() throws {
        let server = try PaperServer("https://paper.example.org")
        let url = try server.endpoint("/api/entries", query: Stream.feed("feed/a+b").query)
        XCTAssertTrue(url.absoluteString.contains("id=feed/a%2Bb"))
    }

    func testCallbackRequiresMatchingStateAndDestination() throws {
        let code = String(repeating: "a", count: 43)
        let callback = try XCTUnwrap(URL(string: "\(DeviceSignIn.redirectURI)?code=\(code)&state=fixture"))
        XCTAssertEqual(try DeviceSignIn.code(from: callback, state: "fixture"), code)
        XCTAssertThrowsError(try DeviceSignIn.code(from: callback, state: "other"))
        let duplicate = try XCTUnwrap(URL(string: callback.absoluteString + "&state=fixture"))
        XCTAssertThrowsError(try DeviceSignIn.code(from: duplicate, state: "fixture"))
        let wrongHost = try XCTUnwrap(URL(string: "\(DeviceSignIn.scheme)://other/callback?code=\(code)&state=fixture"))
        XCTAssertThrowsError(try DeviceSignIn.code(from: wrongHost, state: "fixture"))
    }

    func testDecodeNavigation() throws {
        let navigation: NavigationSnapshot = try fixture("navigation")
        XCTAssertEqual(navigation.unread, 8)
        XCTAssertEqual(navigation.starred, 2)
        XCTAssertEqual(navigation.folders.first?.unread, 5)
        XCTAssertEqual(navigation.folders.first?.feeds.first?.unread, 5)
        XCTAssertEqual(navigation.uncategorized.first?.unread, 3)
        XCTAssertEqual(navigation.savedViews.first?.query, "minminutes:8")
        let folder = try XCTUnwrap(navigation.folders.first)
        let category = Stream.category(folder.id)
        XCTAssertEqual(navigation.title(for: category), "Design")
        XCTAssertEqual(category.query, [
            URLQueryItem(name: "kind", value: "category"),
            URLQueryItem(name: "id", value: "local:folder:1")
        ])
        XCTAssertEqual(navigation.title(for: .feed("local:feed:7")), "Field Notes")
        XCTAssertEqual(navigation.title(for: .view("11")), "Long reads")
    }

    func testDecodeSlimEntries() throws {
        let page: EntryPage = try fixture("entries")
        let entry = try XCTUnwrap(page.items.first)
        XCTAssertEqual(page.continuation, "newest|fixture-cursor")
        XCTAssertEqual(entry.headline, "A map of the harbor")
        XCTAssertEqual(entry.feedTitle, "Field Notes")
        XCTAssertEqual(entry.readingMinutes, 8)
        XCTAssertEqual(entry.date.timeIntervalSince1970, 1_789_041_600)
        XCTAssertFalse(entry.read)
        XCTAssertTrue(entry.starred)
    }

    private func fixture<T: Decodable>(_ name: String) throws -> T {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }

    private func status(version: Int = 1, enabled: Bool, bearer: Bool? = true, pkce: Bool? = true) -> ServerStatus {
        ServerStatus(apiVersion: version, auth: .init(enabled: enabled, bearerTokens: bearer, pkceDeviceFlow: pkce))
    }
}
