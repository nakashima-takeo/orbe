import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `URLSessionHarnessAdapterHTTPTransport` の HTTPS 限定・クロスオリジンリダイレクト検証・
/// `200` 限定・サイズ上限即中断・排他新規作成・キャンセル時部分ファイル削除を
/// `URLProtocol` スタブ経由（外部通信ゼロ）で守る。
///
/// 壊れると何が起きるか: 非 HTTPS 降格リダイレクトが素通りする、拒否理由が `3xx` エラーに潰れる、
/// クロスオリジン遷移で資格情報ヘッダが漏洩する、肥大応答やキャンセル後に壊れた部分ファイルが残る。
final class HarnessAdapterHTTPTransportTests: OrbeTestCase {
  override func tearDown() {
    StubURLProtocol.reset()
    super.tearDown()
  }

  private func makeTransport(maxRedirects: Int = 8) -> URLSessionHarnessAdapterHTTPTransport {
    URLSessionHarnessAdapterHTTPTransport(
      configurationFactory: { reqTimeout, resTimeout in
        let config = URLSessionHarnessAdapterHTTPTransport.makeEphemeralConfiguration(
          requestTimeout: reqTimeout, resourceTimeout: resTimeout)
        config.protocolClasses = [StubURLProtocol.self]
        return config
      },
      maxRedirects: maxRedirects
    )
  }

  /// クロスオリジン HTTPS リダイレクト（拡張子なし遷移先）で `GET` 化・認証/Cookie 除去を行い、
  /// `0o600` ファイル保存と `Content-Length` 不明時の `totalBytes: nil` 正規化を行う。
  func testFetchAndDownloadWithCrossOriginHTTPSRedirect() throws {
    let seenRequests = LockedBox<[URLRequest]>([])
    let targetURL = URL(string: "https://assets.other-origin.example/blob-12345")!
    let payload = Data("zip-payload-bytes".utf8)

    StubURLProtocol.setHandler { proto in
      let req = proto.request
      seenRequests.mutate { $0.append(req) }
      if req.url?.host == "github.example" {
        var redirectReq = URLRequest(url: targetURL)
        redirectReq.httpMethod = "POST"
        redirectReq.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        redirectReq.setValue("sid=secret", forHTTPHeaderField: "Cookie")
        let resp = HTTPURLResponse(
          url: req.url!, statusCode: 302, httpVersion: "HTTP/1.1",
          headerFields: ["Location": targetURL.absoluteString])!
        proto.client?.urlProtocol(proto, wasRedirectedTo: redirectReq, redirectResponse: resp)
        return
      }
      let resp = HTTPURLResponse(
        url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
      proto.client?.urlProtocol(proto, didReceive: resp, cacheStoragePolicy: .notAllowed)
      proto.client?.urlProtocol(proto, didLoad: payload)
      proto.client?.urlProtocolDidFinishLoading(proto)
    }

    let transport = makeTransport()
    let startURL = URL(string: "https://github.example/releases/download/adapter.zip")!
    let dest = TestScratch.caseDir.appendingPathComponent("downloaded.zip")
    let progressLog = LockedBox<[HarnessAdapterTransferProgress]>([])
    let written = try HarnessTestSupport.awaitResult {
      try await transport.downloadFile(from: startURL, to: dest, maxBytes: 1024) { p in
        progressLog.mutate { $0.append(p) }
      }
    }

    XCTAssertEqual(written, Int64(payload.count))
    XCTAssertEqual(try Data(contentsOf: dest), payload)
    var st = stat()
    XCTAssertEqual(lstat(dest.path, &st), 0)
    XCTAssertEqual(st.st_mode & 0o777, 0o600, "ダウンロードファイルは 0600")
    XCTAssertTrue(progressLog.get().allSatisfy { $0.totalBytes == nil })
    XCTAssertEqual(progressLog.get().last?.bytesReceived, Int64(payload.count))

    let second = try XCTUnwrap(seenRequests.get().last)
    XCTAssertEqual(second.url, targetURL)
    XCTAssertEqual(second.httpMethod, "GET")
    XCTAssertNil(second.value(forHTTPHeaderField: "Authorization"))
    XCTAssertNil(second.value(forHTTPHeaderField: "Cookie"))

    let fetched = try HarnessTestSupport.awaitResult {
      try await transport.fetchData(from: startURL, maxBytes: 1024)
    }
    XCTAssertEqual(fetched, payload)
  }

  /// リダイレクト先での非 HTTPS 降格・資格情報付き遷移は `3xx` でなく `.insecureURL`、
  /// 回数上限超過は `.tooManyRedirects`、非 `200` は `.httpError`、既存ファイル上書きは拒否する。
  func testRejectsInsecureRedirectsNon200AndExistingDestination() throws {
    let transport = makeTransport(maxRedirects: 2)
    let origin = URL(string: "https://origin.example/start.zip")!

    for badLocation in ["http://downgrade.example/a.zip", "https://u:p@cred.example/a.zip"] {
      let badURL = URL(string: badLocation)!
      StubURLProtocol.setHandler { proto in
        let resp = HTTPURLResponse(
          url: proto.request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
          headerFields: ["Location": badLocation])!
        proto.client?.urlProtocol(
          proto, wasRedirectedTo: URLRequest(url: badURL), redirectResponse: resp)
      }
      let dest = TestScratch.caseDir.appendingPathComponent("bad-\(UUID().uuidString).zip")
      XCTAssertThrowsError(
        try HarnessTestSupport.awaitResult {
          try await transport.downloadFile(from: origin, to: dest, maxBytes: 1024) { _ in }
        }
      ) { error in
        if case .insecureURL = error as? HarnessAdapterError { return }
        XCTFail("3xx ではなく insecureURL を期待 (\(badLocation)): \(error)")
      }
      XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
    }

    StubURLProtocol.setHandler { proto in
      let next = URL(string: "https://origin.example/hop-\(UUID().uuidString)")!
      let resp = HTTPURLResponse(
        url: proto.request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
        headerFields: ["Location": next.absoluteString])!
      proto.client?.urlProtocol(
        proto, wasRedirectedTo: URLRequest(url: next), redirectResponse: resp)
    }
    XCTAssertThrowsError(
      try HarnessTestSupport.awaitResult {
        try await transport.fetchData(from: origin, maxBytes: 64)
      }
    ) { error in
      XCTAssertEqual(error as? HarnessAdapterError, .tooManyRedirects(2))
    }

    for status in [206, 404, 500] {
      assertStatusRejected(status, transport: transport, url: origin)
    }
    try assertExistingDestinationRejected(transport: transport, url: origin)
  }

  private func assertStatusRejected(
    _ status: Int, transport: URLSessionHarnessAdapterHTTPTransport, url: URL
  ) {
    StubURLProtocol.setHandler { proto in
      let resp = HTTPURLResponse(
        url: proto.request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
      proto.client?.urlProtocol(proto, didReceive: resp, cacheStoragePolicy: .notAllowed)
      proto.client?.urlProtocolDidFinishLoading(proto)
    }
    XCTAssertThrowsError(
      try HarnessTestSupport.awaitResult { try await transport.fetchData(from: url, maxBytes: 64) }
    ) { XCTAssertEqual($0 as? HarnessAdapterError, .httpError(statusCode: status)) }
  }

  private func assertExistingDestinationRejected(
    transport: URLSessionHarnessAdapterHTTPTransport, url: URL
  ) throws {
    let existing = TestScratch.caseDir.appendingPathComponent("already.zip")
    try Data("keep".utf8).write(to: existing)
    XCTAssertThrowsError(
      try HarnessTestSupport.awaitResult {
        try await transport.downloadFile(from: url, to: existing, maxBytes: 64) { _ in }
      }
    ) { error in
      if case .ioFailure = error as? HarnessAdapterError { return }
      XCTFail("既存ファイル上書きは ioFailure: \(error)")
    }
    XCTAssertEqual(try Data(contentsOf: existing), Data("keep".utf8))
  }

  /// `expectedContentLength` 超過・チャンク累積超過・進行中キャンセルはいずれも即中断し部分ファイルを削除する。
  func testSizeLimitAndCancellationCleanUpPartialFile() throws {
    let transport = makeTransport()
    let url = URL(string: "https://origin.example/large.zip")!

    // Content-Length 宣言超過（Content-Type 明示で CFNetwork の MIME sniffing 保留を避け即中断を観察）
    let headerCancelled = LockedBox(false)
    StubURLProtocol.setHandler(
      start: { proto in
        let resp = HTTPURLResponse(
          url: url, statusCode: 200, httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": "application/octet-stream", "Content-Length": "100"])!
        proto.client?.urlProtocol(proto, didReceive: resp, cacheStoragePolicy: .notAllowed)
      },
      stop: { _ in headerCancelled.set(true) })
    let destHeader = TestScratch.caseDir.appendingPathComponent("header-over.zip")
    XCTAssertThrowsError(
      try HarnessTestSupport.awaitResult {
        try await transport.downloadFile(from: url, to: destHeader, maxBytes: 16) { _ in }
      }
    ) { error in
      XCTAssertEqual(error as? HarnessAdapterError, .responseTooLarge(limitBytes: 16))
    }
    XCTAssertTrue(headerCancelled.get(), "Content-Length 超過でボディ受信前に中断される")
    XCTAssertFalse(FileManager.default.fileExists(atPath: destHeader.path))

    // Content-Length 偽装でチャンク累積超過
    StubURLProtocol.setHandler { proto in
      let resp = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
      proto.client?.urlProtocol(proto, didReceive: resp, cacheStoragePolicy: .notAllowed)
      proto.client?.urlProtocol(proto, didLoad: Data(repeating: 0x41, count: 10))
      proto.client?.urlProtocol(proto, didLoad: Data(repeating: 0x42, count: 10))
      proto.client?.urlProtocolDidFinishLoading(proto)
    }
    let destChunk = TestScratch.caseDir.appendingPathComponent("chunk-over.zip")
    XCTAssertThrowsError(
      try HarnessTestSupport.awaitResult {
        try await transport.downloadFile(from: url, to: destChunk, maxBytes: 16) { _ in }
      }
    ) { error in
      XCTAssertEqual(error as? HarnessAdapterError, .responseTooLarge(limitBytes: 16))
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: destChunk.path))

    assertInFlightCancellationCleansPartialFile(transport: transport, url: url)
  }

  private func assertInFlightCancellationCleansPartialFile(
    transport: URLSessionHarnessAdapterHTTPTransport, url: URL
  ) {
    let started = LockedBox(false)
    StubURLProtocol.setHandler(
      start: { proto in
        let resp = HTTPURLResponse(
          url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        proto.client?.urlProtocol(proto, didReceive: resp, cacheStoragePolicy: .notAllowed)
        proto.client?.urlProtocol(proto, didLoad: Data(repeating: 0x43, count: 8))
        started.set(true)
      },
      stop: { proto in
        proto.client?.urlProtocol(proto, didFailWithError: URLError(.cancelled))
      })
    let destCancel = TestScratch.caseDir.appendingPathComponent("cancel.zip")
    let outcome = LockedBox<Result<Int64, Error>?>(nil)
    let noop: @Sendable (HarnessAdapterTransferProgress) -> Void = { _ in }
    let task = Task {
      do {
        let count = try await transport.downloadFile(
          from: url, to: destCancel, maxBytes: 1024, onProgress: noop)
        outcome.set(.success(count))
      } catch {
        outcome.set(.failure(error))
      }
    }
    XCTAssertTrue(waitUntil(10) { started.get() }, "部分チャンク受信まで進んだ")
    task.cancel()
    XCTAssertTrue(waitUntil(10) { outcome.get() != nil }, "キャンセル後に完了した")
    if case .failure(let error) = outcome.get() {
      XCTAssertEqual(error as? HarnessAdapterError, .cancelled)
    } else {
      XCTFail("expected cancelled, got \(String(describing: outcome.get()))")
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: destCancel.path))
  }
}

private final class StubURLProtocol: URLProtocol {
  private struct Handlers {
    var start: ((StubURLProtocol) -> Void)?
    var stop: ((StubURLProtocol) -> Void)?
  }

  private static let handlers = LockedBox(Handlers())

  static func setHandler(
    start: @escaping (StubURLProtocol) -> Void,
    stop: ((StubURLProtocol) -> Void)? = nil
  ) {
    handlers.set(Handlers(start: start, stop: stop))
  }

  static func reset() {
    handlers.set(Handlers())
  }

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    Self.handlers.get().start?(self)
  }

  override func stopLoading() {
    Self.handlers.get().stop?(self)
  }
}
