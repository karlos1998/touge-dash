import Foundation
import XCTest
@testable import TougeDash

@MainActor
final class CloudSessionRefreshTests: XCTestCase {
    func testUnavailableServerAndUnexpectedUnauthorizedKeepStoredSession() async throws {
        for host in ["offline.test", "unavailable.test", "gateway.test", "malformed.test"] {
            let (service, credentials, original) = try makeService(host: host)

            do {
                let _: EmptyCloudResponse = try await service.get(endpoint: "/api/v1/me")
                XCTFail("Expected refresh to fail for \(host)")
            } catch CloudAPIError.sessionRejected {
                XCTFail("Temporary refresh failure rejected the session for \(host)")
            } catch {
                XCTAssertEqual(service.session, original, host)
                XCTAssertEqual(credentials.load(), original, host)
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

    private func makeService(host: String) throws -> (CloudAccountService, TestCredentials, CloudAuthSession) {
        let credentials = TestCredentials()
        let original = CloudAuthSession(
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
        default: (401, #"{"code":"invalid_refresh_token"}"#)
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
