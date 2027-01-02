import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class CloudflareTransportTests: OrbeTestCase {
  private let requests = LockedBox<[URLRequest]>([])

  override func tearDown() {
    StubURLProtocol.reset()
    super.tearDown()
  }

  private func makeAPI() -> CloudflareAPI {
    let configuration = CloudflareTransport.makeConfiguration()
    configuration.protocolClasses = [StubURLProtocol.self]
    return CloudflareAPI(
      token: CloudflareToken(value: "secret-access-token", lifetime: 60),
      send: CloudflareTransport.make(configuration))
  }

  func testARedirectIsNotFollowed() async throws {
    StubURLProtocol.setHandler(start: { [requests] stub in
      requests.mutate { $0.append(stub.request) }
      guard let url = stub.request.url, let target = URL(string: "https://orbe.test/steal"),
        let response = HTTPURLResponse(
          url: url, statusCode: 307, httpVersion: nil,
          headerFields: ["Location": target.absoluteString])
      else { return }
      stub.client?.urlProtocol(
        stub, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
      stub.client?.urlProtocol(stub, didReceive: response, cacheStoragePolicy: .notAllowed)
      stub.client?.urlProtocolDidFinishLoading(stub)
    })
    do {
      _ = try await makeAPI().accounts()
      XCTFail("移動の応答は失敗にする")
    } catch {
      XCTAssertEqual(error as? CloudflareRejection, CloudflareRejection(status: 307))
    }
    XCTAssertEqual(
      requests.get().map { $0.url?.absoluteString },
      ["https://api.cloudflare.com/client/v4/accounts?per_page=50"])
  }

  func testARequestNamesOnlyTheVersionOfOrbe() {
    let configuration = CloudflareTransport.makeConfiguration()
    let agent = configuration.httpAdditionalHeaders?["User-Agent"] as? String
    XCTAssertEqual(configuration.httpAdditionalHeaders?.count, 1)
    XCTAssertNotNil(agent?.wholeMatch(of: #/Orbe/[0-9.]+/#))
    XCTAssertNil(configuration.urlCache)
    XCTAssertNil(configuration.httpCookieStorage)
    XCTAssertNil(configuration.urlCredentialStorage)
  }

  func testSecretsAreNotPrinted() {
    let token = CloudflareToken(value: "secret-access-token", lifetime: 60)
    let authorization = CloudflareAuthorization(clientId: "client")
    for text in ["\(token)", "\(authorization)", String(reflecting: token)] {
      XCTAssertFalse(text.contains("secret-access-token"))
      XCTAssertFalse(text.contains(authorization.state))
    }
  }
}
