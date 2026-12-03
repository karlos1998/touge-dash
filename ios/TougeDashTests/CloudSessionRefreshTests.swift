import Foundation
import XCTest
@testable import TougeDash

@MainActor
final class CloudSessionRefreshTests: XCTestCase {
    func testUnavailableServerAndUnexpectedUnauthorizedKeepStoredSession() async throws {
        for host in ["offline.test", "unavailable.test", "gateway.test", "malformed.test", "wrong-account.test"] {
            let (service, credentials, original) = try makeService(host: host)

            do {
                let _: EmptyCloudResponse = try await service.get(endpoint: "/api/v1/me")
                XCTFail("Expected refresh to fail for \(host)")
            } catch CloudAPIError.sessionRejected {
                XCTFail("Temporary refresh failure rejected the session for \(host)")
            } catch {
                if host == "wrong-account.test" {
                    guard case CloudAPIError.invalidResponse = error else {
                        XCTFail("Expected an invalid response for a different account, got \(error)")
                        continue
                    }
                }
                let saved = try XCTUnwrap(credentials.load())
                XCTAssertEqual(saved.refreshToken, original.refreshToken, host)
                XCTAssertNotNil(saved.refreshRequestID, host)
                XCTAssertEqual(service.session, saved, host)
            }
        }
    }

    func testConfirmedInvalidRefreshTokenClearsStoredSession() async throws {
        let (service, credentials, _) = try makeService(host: "expired.test")

        do {
            let _: EmptyCloudResponse = try await service.get(endpoint: "/api/v1/me")
            XCTFail("Expected the API to reject the expired session")
        } catch CloudAPIError.sessionRejected {
            XCTAssertNil(service.session)
            XCTAssertNil(credentials.load())
        }
    }

    func testRetryAfterRestartReusesThePersistedRequestKey() async throws {
        let (service, credentials, _) = try makeService(host: "offline.test")
        do {
            let _: EmptyCloudResponse = try await service.get(endpoint: "/api/v1/me")
            XCTFail("Expected a connection failure")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
        let saved = try XCTUnwrap(credentials.load())
        let requestID = try XCTUnwrap(saved.refreshRequestID)
        let (reopened, _, _) = try makeService(host: "\(requestID.uuidString.lowercased()).retry.test", credentials: credentials)
        do {
            let _: EmptyCloudResponse = try await reopened.get(endpoint: "/api/v1/me")
            XCTFail("The mock API reports a temporary error with the correct retry key")
        } catch CloudAPIError.server(let status, _) {
            XCTAssertEqual(status, 503)
        }
        XCTAssertEqual(credentials.load(), saved)
    }

    private func makeService(
        host: String, credentials: TestCredentials = TestCredentials()
    ) throws -> (CloudAccountService, TestCredentials, CloudAuthSession) {
        let original = credentials.load() ?? CloudAuthSession(
            accessToken: "expired", accessTokenExpiresAt: Date(timeIntervalSince1970: 0), refreshToken: "refresh",
            account: CloudAccount(id: UUID(), email: "driver@example.test", displayName: "Driver")
        )
        credentials.save(original)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RefreshURLProtocol.self]
        let addressKey = "TougeDash.cloud.serverAddress"
        let previousAddress = UserDefaults.standard.object(forKey: addressKey)
        defer { UserDefaults.standard.set(previousAddress, forKey: addressKey) }
        let service = CloudAccountService(urlSession: URLSession(configuration: config), credentialStore: credentials)
        service.serverAddress = "https://\(host)"
        return (service, credentials, original)
    }
}

private final class TestCredentials: CloudSessionStore {
    private var session: CloudAuthSession?

    func load() -> CloudAuthSession? { session }
    func save(_ value: CloudAuthSession) { session = value }
    func clear() { session = nil }
}

private final class RefreshURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.path == "/api/v1/auth/refresh", url.host != "offline.test" else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let (status, body): (Int, String) = switch url.host {
        case "unavailable.test": (503, "{}")
        case "gateway.test": (401, "{}")
        case "malformed.test": (200, "{}")
        case "wrong-account.test":
            (200, #"{"accessToken":"other","accessTokenExpiresAt":"2099-01-01T00:00:00Z","refreshToken":"other","account":{"id":"00000000-0000-0000-0000-000000000001","email":"other@example.test","displayName":"Other"}}"#)
        case let host? where host.hasSuffix(".retry.test") &&
            host.components(separatedBy: ".").first == request.value(forHTTPHeaderField: "Idempotency-Key")?.lowercased():
            (503, "{}")
        default: (401, #"{"code":"invalid_refresh_token"}"#)
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
