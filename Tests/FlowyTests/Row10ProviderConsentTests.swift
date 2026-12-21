import XCTest
@testable import Flowy

private final class ForbiddenProviderRequest: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.scheme == "gatefixture"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        XCTFail("B2: dispatched a request to a nonlocal saved endpoint")
        client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }

    override func stopLoading() {}
}

final class Row10ProviderConsentTests: XCTestCase {
    @MainActor
    func testAppearancePreservesStatusButExplicitRefreshRejectsSavedEndpoint() async {
        let config = AppConfig(ollamaEnabled: false, ollamaEndpoint: "gatefixture://nonlocal.invalid/private-path")
        let manager = OllamaManager()
        manager.installStatus = .running
        manager.installedModels = ["previous"]

        await manager.checkStatus(endpoint: config.ollamaEndpoint)
        XCTAssertEqual(manager.installStatus, .running)
        XCTAssertEqual(manager.installedModels, ["previous"])

        await manager.checkStatus(endpoint: config.ollamaEndpoint, userInitiated: true)
        XCTAssertEqual(manager.installStatus, .stopped)
        XCTAssertTrue(manager.installedModels.isEmpty)
        XCTAssertFalse(manager.installMessage.isEmpty)
        manager.pullModel("fixture", endpoint: config.ollamaEndpoint)
        XCTAssertNil(manager.pullStates["fixture"])
    }

    func testNonlocalTagsAndPullFailBeforeDispatch() async {
        XCTAssertTrue(URLProtocol.registerClass(ForbiddenProviderRequest.self))
        defer { URLProtocol.unregisterClass(ForbiddenProviderRequest.self) }
        let endpoint = "gatefixture://nonlocal.invalid/private-path"
        do {
            _ = try await OllamaClient.listModels(endpoint: endpoint)
            XCTFail("Accepted nonlocal tags")
        } catch {
            XCTAssertTrue(error is FlowyError)
        }
        do {
            for try await _ in OllamaClient.pull(endpoint: endpoint, model: "fixture") {}
            XCTFail("Accepted nonlocal pull")
        } catch {
            XCTAssertTrue(error is FlowyError)
        }
    }

    func testOnlyBareLoopbackEndpointsProduceNumericTargets() {
        XCTAssertEqual(OllamaClient.loopback("http://localhost:11434/"), "http://127.0.0.1:11434")
        XCTAssertEqual(OllamaClient.loopback("http://127.0.0.1"), "http://127.0.0.1:80")
        XCTAssertEqual(OllamaClient.loopback("http://[::1]:65535"), "http://[::1]:65535")
        for endpoint in ["http://localhost.invalid", "http://127.0.0.1@remote.invalid",
                         "http://user:secret@localhost", "https://localhost", "http://[::2]",
                         "http://localhost:0", "http://localhost:65536", "http://localhost/private",
                         "http://localhost?q", "http://localhost#fragment"] {
            XCTAssertNil(OllamaClient.loopback(endpoint), endpoint)
        }
    }

    func testProviderSessionDisablesProxiesAndRefusesRedirects() throws {
        let session = OllamaClient.localSession
        XCTAssertTrue(try XCTUnwrap(session.configuration.connectionProxyDictionary).isEmpty)
        XCTAssertFalse(session.configuration.httpShouldSetCookies)
        let delegate = try XCTUnwrap(session.delegate as? URLSessionTaskDelegate)
        let source = try XCTUnwrap(URL(string: "http://127.0.0.1:11434/api/pull"))
        let target = try XCTUnwrap(URL(string: "https://nonlocal.invalid/private"))
        let response = try XCTUnwrap(HTTPURLResponse(url: source, statusCode: 307, httpVersion: nil,
                                                    headerFields: ["Location": target.absoluteString]))
        let task = session.dataTask(with: source)
        defer { task.cancel() }
        let declined = expectation(description: "Redirect decision")
        delegate.urlSession?(session, task: task, willPerformHTTPRedirection: response,
                             newRequest: URLRequest(url: target)) { decision in
            XCTAssertNil(decision)
            declined.fulfill()
        }
        wait(for: [declined], timeout: 1)
    }
}
