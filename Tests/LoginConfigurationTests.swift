import XCTest
import UIKit
import Alamofire
@testable import MrNanGuoSDK

final class LoginConfigurationTests: XCTestCase {
    func testInvalidEndpointsDoNotCrashStartupAndReturnFailure() {
        let addresses: [URL?] = [
            nil,
            URL(string: ""),
            URL(string: "example.com"),
            URL(string: "/login"),
            URL(string: "https:/login"),
            URL(string: "ftp://example.com/login"),
        ]
        let finished = expectation(description: "Every invalid endpoint completes once")
        finished.expectedFulfillmentCount = addresses.count
        finished.assertForOverFulfill = true
        let defaults = UserDefaults.standard
        let key = MrNanGuoSDK.loginStorageKey
        let previousValue = defaults.object(forKey: key)
        defer {
            if let previousValue = previousValue {
                defaults.set(previousValue, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        DispatchQueue.main.async {
            defaults.set("https://example.com/existing-session", forKey: key)
            for address in addresses {
                MrNanGuoSDK.configure(.init(
                    launchImage: nil,
                    loginURL: address,
                    makeLoginViewController: { UIViewController() }
                ))
                let root = MrNanGuoSDK.makeRootViewController()
                root.loadViewIfNeeded()
                var returnedFromRequest = false
                MNGSessionService.shared.requestLogin(type: "test", code: "unused") { path in
                    XCTAssertTrue(Thread.isMainThread)
                    XCTAssertTrue(returnedFromRequest, "Failure must be delivered asynchronously")
                    XCTAssertNil(path)
                    XCTAssertEqual(defaults.string(forKey: key), "https://example.com/existing-session")
                    finished.fulfill()
                }
                returnedFromRequest = true
            }
        }
        wait(for: [finished], timeout: 5)
    }

    func testValidHTTPSEndpointIsPreserved() {
        let finished = expectation(description: "Valid configuration")
        DispatchQueue.main.async {
            for text in ["https://example.com/login", "http://127.0.0.1/login"] {
                let address = URL(string: text)!
                MrNanGuoSDK.configure(.init(
                    launchImage: nil, loginURL: address,
                    makeLoginViewController: { UIViewController() }
                ))
                XCTAssertEqual(MrNanGuoSDK.configuration.loginURL, address)
                XCTAssertTrue(MrNanGuoSDK.makeRootViewController() is MNGEntryViewController)
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
    }
}


private final class MNGLoginURLProtocol: URLProtocol {
    static var onRequest: (@MainActor (URLRequest) -> Void)?
    static var responseBody = Data(#"{"data":{"rl":"https://example.com/page"}}"#.utf8)
    static var responseError: Error?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        DispatchQueue.main.async {
            Self.onRequest?(self.request)
            if let error = Self.responseError {
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            }
            let response = HTTPURLResponse(url: self.request.url!, statusCode: 200,
                                           httpVersion: nil, headerFields: nil)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Self.responseBody)
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

extension LoginConfigurationTests {
    @MainActor
    private func installMockLoginSession() -> () -> Void {
        let service = MNGSessionService.shared
        let originalSession = service.loginRequestSession
        let defaults = UserDefaults.standard
        let key = MrNanGuoSDK.loginStorageKey
        let originalCache = defaults.object(forKey: key)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MNGLoginURLProtocol.self]
        service.loginRequestSession = Session(configuration: configuration)
        return {
            service.loginRequestSession = originalSession
            MNGLoginURLProtocol.onRequest = nil
            MNGLoginURLProtocol.responseBody = Data(#"{"data":{"rl":"https://example.com/page"}}"#.utf8)
            MNGLoginURLProtocol.responseError = nil
            if let originalCache {
                defaults.set(originalCache, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }

    @MainActor
    private func loginResult() async -> Result<String, MrNanGuoSDK.LoginError> {
        await withCheckedContinuation { continuation in
            MNGSessionService.shared.requestLoginResult(type: "test", code: "not-a-real-credential") {
                continuation.resume(returning: $0)
            }
        }
    }

    @MainActor
    func testLegacyCallbackPreservesNilEmptyStringAndAddress() async {
        let restore = installMockLoginSession()
        defer { restore() }
        MrNanGuoSDK.configure(.init(launchImage: nil, loginURL: URL(string: "https://login.example.com/login"),
                                   makeLoginViewController: { UIViewController() }))
        let cases: [(String, Error?, String?)] = [
            (#"{"other":"value"}"#, nil, nil),
            ("invalid JSON", nil, nil),
            ("", URLError(.notConnectedToInternet), nil),
            (#"{"data":{}}"#, nil, ""),
            (#"{"data":{"rl":"https://example.com/page"}}"#, nil, "https://example.com/page"),
        ]
        for (body, error, expected) in cases {
            MNGLoginURLProtocol.responseBody = Data(body.utf8)
            MNGLoginURLProtocol.responseError = error
            let path: String? = await withCheckedContinuation { continuation in
                MNGSessionService.shared.requestLogin(type: "test", code: "not-a-real-credential") { path in
                    XCTAssertTrue(Thread.isMainThread)
                    continuation.resume(returning: path)
                }
            }
            XCTAssertEqual(path, expected)
        }
    }

    @MainActor
    func testLoginWaitsForSharedProviderThenUsesCachedAddress() async throws {
        let restore = installMockLoginSession()
        defer { restore() }
        let started = expectation(description: "Provider started")
        var resumeProvider: CheckedContinuation<URL?, Error>?
        var providerCalls = 0
        var requestCalls = 0
        var providerFinished = false
        MNGLoginURLProtocol.onRequest = { request in
            XCTAssertTrue(providerFinished)
            XCTAssertEqual(request.url?.host, "login.example.com")
            requestCalls += 1
        }
        MrNanGuoSDK.configure(.init(launchImage: nil, loginURLProvider: {
            providerCalls += 1
            return try await withCheckedThrowingContinuation { continuation in
                resumeProvider = continuation
                started.fulfill()
            }
        }, makeLoginViewController: { UIViewController() }))
        _ = MrNanGuoSDK.makeRootViewController()
        XCTAssertEqual(providerCalls, 0, "Startup must not fetch the address")
        let first = Task { await self.loginResult() }
        let second = Task { await self.loginResult() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(providerCalls, 1)
        XCTAssertEqual(requestCalls, 0, "No login request is allowed before address resolution")
        providerFinished = true
        try XCTUnwrap(resumeProvider).resume(returning: URL(string: "https://login.example.com/login"))
        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertEqual(try firstResult.get(), "https://example.com/page")
        XCTAssertEqual(try secondResult.get(), "https://example.com/page")
        let cached = await loginResult()
        XCTAssertEqual(try cached.get(), "https://example.com/page")
        XCTAssertEqual(providerCalls, 1)
        XCTAssertEqual(requestCalls, 3)
    }

    @MainActor
    func testProviderFailureIsReportedAndCanBeRetried() async throws {
        let restore = installMockLoginSession()
        defer { restore() }
        var calls = 0
        MNGLoginURLProtocol.onRequest = { _ in XCTFail("An empty endpoint must not send a login request") }
        MrNanGuoSDK.configure(.init(launchImage: nil, loginURLProvider: {
            calls += 1
            if calls == 1 { throw URLError(.notConnectedToInternet) }
            return nil
        }, makeLoginViewController: { UIViewController() }))
        let first = await loginResult()
        guard case .failure(.configurationFailed(let error)) = first else {
            return XCTFail("Expected an address acquisition error")
        }
        XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        let retry = await loginResult()
        XCTAssertEqual(try retry.get(), "")
        let cached = await loginResult()
        XCTAssertEqual(try cached.get(), "")
        XCTAssertEqual(calls, 2, "Only successful results should be cached")
    }

    @MainActor
    func testTimeoutDoesNotWaitForNoncooperativeProviderOrAcceptLateResult() async throws {
        let restore = installMockLoginSession()
        defer { restore() }
        var lateProvider: CheckedContinuation<URL?, Error>?
        var calls = 0
        MNGLoginURLProtocol.onRequest = { _ in XCTFail("A timed-out provider must not send a request later") }
        MrNanGuoSDK.configure(.init(launchImage: nil, loginURLProvider: {
            calls += 1
            if calls > 1 { return nil }
            return try await withCheckedThrowingContinuation { lateProvider = $0 }
        }, loginURLProviderTimeout: 0.05, makeLoginViewController: { UIViewController() }))
        let timedOut = await loginResult()
        guard case .failure(.configurationTimedOut) = timedOut else {
            return XCTFail("Expected an address acquisition timeout")
        }
        let retry = await loginResult()
        XCTAssertEqual(try retry.get(), "")
        try XCTUnwrap(lateProvider).resume(returning: URL(string: "https://late.example.com/login"))
        await Task.yield()
        let cached = await loginResult()
        XCTAssertEqual(try cached.get(), "")
        XCTAssertEqual(calls, 2)
    }

    @MainActor
    func testReconfigurationRejectsPendingProviderResult() async throws {
        let restore = installMockLoginSession()
        defer { restore() }
        let started = expectation(description: "Old provider started")
        var oldProvider: CheckedContinuation<URL?, Error>?
        MNGLoginURLProtocol.onRequest = { _ in XCTFail("An obsolete configuration must not send a request") }
        MrNanGuoSDK.configure(.init(launchImage: nil, loginURLProvider: {
            try await withCheckedThrowingContinuation {
                oldProvider = $0
                started.fulfill()
            }
        }, makeLoginViewController: { UIViewController() }))
        let pending = Task { await self.loginResult() }
        await fulfillment(of: [started], timeout: 2)
        MrNanGuoSDK.configure(.init(launchImage: nil, loginURLProvider: { nil },
                                   makeLoginViewController: { UIViewController() }))
        guard case .failure(.configurationChanged) = await pending.value else {
            return XCTFail("Expected pending callers to reject an obsolete configuration")
        }
        try XCTUnwrap(oldProvider).resume(returning: URL(string: "https://old.example.com/login"))
        let current = await loginResult()
        XCTAssertEqual(try current.get(), "")
    }

    @MainActor
    func testEmptyAndInvalidProviderAddressesHaveDifferentResults() async throws {
        let restore = installMockLoginSession()
        defer { restore() }
        MNGLoginURLProtocol.onRequest = { _ in XCTFail("Invalid and empty addresses must not send requests") }
        MrNanGuoSDK.configure(.init(launchImage: nil, loginURLProvider: { URL(string: "") },
                                   makeLoginViewController: { UIViewController() }))
        let empty = await loginResult()
        XCTAssertEqual(try empty.get(), "")
        MrNanGuoSDK.configure(.init(launchImage: nil, loginURLProvider: { URL(string: "relative-address") },
                                   makeLoginViewController: { UIViewController() }))
        guard case .failure(.invalidLoginURL) = await loginResult() else {
            return XCTFail("Expected invalid address failure")
        }
    }
}
