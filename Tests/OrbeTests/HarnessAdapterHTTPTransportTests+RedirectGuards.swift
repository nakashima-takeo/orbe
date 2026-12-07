import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessAdapterHTTPTransferDelegate.willPerformHTTPRedirection` の
/// キャンセル済み・先行拒否済み・完了済みガード（非追跡・先行エラー非上書き）を守る。
extension HarnessAdapterHTTPTransportTests {
  private struct RedirectFixture {
    let origin = URL(string: "https://origin.example/start.zip")!
    let insecure = URL(string: "http://evil.example/downgrade.zip")!
    let validNext = URL(string: "https://next.example/ok.zip")!
    let session: URLSession
    let task: URLSessionDataTask
    let response: HTTPURLResponse

    init() {
      session = URLSession(configuration: .ephemeral)
      task = session.dataTask(with: origin)
      response = HTTPURLResponse(
        url: origin, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: nil)!
    }
  }

  /// キャンセル後・先行拒否後・完了後に到達したリダイレクトはいずれも追跡せず（`nil`）、
  /// `.cancelled` や先行拒否エラーを後続のリダイレクト失敗で上書きしない。
  func testRedirectDelegateGuardsAfterCancelRejectionAndCompletion() throws {
    let fx = RedirectFixture()
    defer { fx.session.invalidateAndCancel() }

    // 1. キャンセル後: onProgress で直列 delegateQueue を保持し、自動完了と競合せず非追跡・非上書きを検証。
    assertCancelledRedirectGuard(fx)

    // 2. 先行拒否（404）後: 正当・非 HTTPS いずれのリダイレクトも追跡せず先行エラーを保持する。
    let (rejectedDelegate, rejectedOutcome) = startMemoryDelegate(url: fx.origin, finishOK: false)
    let resp404 = HTTPURLResponse(
      url: fx.origin, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
    var disposition: URLSession.ResponseDisposition?
    rejectedDelegate.urlSession(fx.session, dataTask: fx.task, didReceive: resp404) {
      disposition = $0
    }
    XCTAssertEqual(disposition, .cancel)
    XCTAssertNil(invokeRedirect(rejectedDelegate, fx: fx, nextURL: fx.validNext))
    XCTAssertNil(invokeRedirect(rejectedDelegate, fx: fx, nextURL: fx.insecure))
    rejectedDelegate.urlSession(
      fx.session, task: fx.task, didCompleteWithError: URLError(.cancelled))
    pumpMain(until: { rejectedOutcome.get() != nil }, "先行拒否 delegate 完了待ち")
    assertAdapterError(rejectedOutcome.get(), equals: .httpError(statusCode: 404))

    // 3. 完了後: 200 OK で自然完了させ（セッション即破棄）、後続リダイレクトを追跡しない。
    let (completedDelegate, completedOutcome) = startMemoryDelegate(url: fx.origin, finishOK: true)
    pumpMain(until: { completedOutcome.get() != nil }, "完了済み delegate 完了待ち")
    if case .failure(let error) = completedOutcome.get() {
      XCTFail("自然完了を期待: \(error)")
    }
    XCTAssertNil(invokeRedirect(completedDelegate, fx: fx, nextURL: fx.validNext))
  }

  private func assertCancelledRedirectGuard(_ fx: RedirectFixture) {
    let dest = TestScratch.caseDir.appendingPathComponent("cancelled-redirect.zip")
    let fd = Darwin.open(dest.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    XCTAssertGreaterThanOrEqual(fd, 0)
    let entered = LockedBox(false)
    let timedOut = LockedBox(false)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }

    let delegate = HarnessAdapterHTTPTransferDelegate(
      mode: .file(
        destination: dest, fd: fd,
        onProgress: { _ in
          let first = entered.mutate { flag -> Bool in
            guard !flag else { return false }
            flag = true
            return true
          }
          if first, release.wait(timeout: .now() + 10) == .timedOut { timedOut.set(true) }
        }),
      maxBytes: 64, redirectLimit: 2, requestTimeout: 5)
    let config = URLSessionHarnessAdapterHTTPTransport.makeEphemeralConfiguration(
      requestTimeout: 5, resourceTimeout: 5)
    config.protocolClasses = [StubURLProtocol.self]
    StubURLProtocol.setHandler(
      start: { proto in
        let resp = HTTPURLResponse(
          url: fx.origin, statusCode: 200, httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": "application/octet-stream"])!
        proto.client?.urlProtocol(proto, didReceive: resp, cacheStoragePolicy: .notAllowed)
      },
      stop: { $0.client?.urlProtocol($0, didFailWithError: URLError(.cancelled)) })

    let outcome = LockedBox<Result<URLSessionHarnessAdapterHTTPTransport.TransferResult, Error>?>(
      nil)
    Task {
      do {
        outcome.set(
          .success(
            try await withCheckedThrowingContinuation {
              delegate.start(url: fx.origin, configuration: config, continuation: $0)
            }))
      } catch { outcome.set(.failure(error)) }
    }
    pumpMain(until: { entered.get() }, "onProgress で直列 delegateQueue を保持")
    delegate.cancelFromTask()
    XCTAssertNil(outcome.get(), "delegateQueue 保持中は完了確定しない")
    XCTAssertNil(
      invokeRedirect(delegate, fx: fx, nextURL: fx.validNext),
      "キャンセル後の正当 HTTPS リダイレクトを追跡しない")
    XCTAssertNil(
      invokeRedirect(delegate, fx: fx, nextURL: fx.insecure),
      "キャンセル後の非 HTTPS リダイレクトを追跡しない")
    release.signal()
    pumpMain(until: { outcome.get() != nil }, "CFNetwork 自動キャンセル完了待ち")
    XCTAssertFalse(timedOut.get(), "onProgress 保持セマフォがタイムアウトしてはならない")
    assertAdapterError(outcome.get(), equals: .cancelled)
    XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
  }

  private func startMemoryDelegate(url: URL, finishOK: Bool) -> (
    HarnessAdapterHTTPTransferDelegate,
    LockedBox<Result<URLSessionHarnessAdapterHTTPTransport.TransferResult, Error>?>
  ) {
    let delegate = HarnessAdapterHTTPTransferDelegate(
      mode: .memory, maxBytes: 64, redirectLimit: 2, requestTimeout: 5)
    let config = URLSessionHarnessAdapterHTTPTransport.makeEphemeralConfiguration(
      requestTimeout: 5, resourceTimeout: 5)
    config.protocolClasses = [StubURLProtocol.self]
    let started = LockedBox(false)
    StubURLProtocol.setHandler { proto in
      started.set(true)
      guard finishOK else { return }
      let resp = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
      proto.client?.urlProtocol(proto, didReceive: resp, cacheStoragePolicy: .notAllowed)
      proto.client?.urlProtocolDidFinishLoading(proto)
    }
    let outcome = LockedBox<Result<URLSessionHarnessAdapterHTTPTransport.TransferResult, Error>?>(
      nil)
    Task {
      do {
        let res = try await withCheckedThrowingContinuation {
          delegate.start(url: url, configuration: config, continuation: $0)
        }
        outcome.set(.success(res))
      } catch {
        outcome.set(.failure(error))
      }
    }
    pumpMain(until: { started.get() }, "memory delegate 開始待ち")
    return (delegate, outcome)
  }

  private func invokeRedirect(
    _ delegate: HarnessAdapterHTTPTransferDelegate,
    fx: RedirectFixture,
    nextURL: URL
  ) -> URLRequest? {
    var result: URLRequest?
    var called = false
    delegate.urlSession(
      fx.session, task: fx.task, willPerformHTTPRedirection: fx.response,
      newRequest: URLRequest(url: nextURL)
    ) {
      result = $0
      called = true
    }
    XCTAssertTrue(called, "willPerformHTTPRedirection は同期的に completionHandler を呼ぶ")
    return result
  }

  private func assertAdapterError(
    _ result: Result<URLSessionHarnessAdapterHTTPTransport.TransferResult, Error>?,
    equals expected: HarnessAdapterError,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    if case .failure(let error) = result {
      XCTAssertEqual(error as? HarnessAdapterError, expected, file: file, line: line)
    } else {
      XCTFail(
        "expected \(expected), got \(String(describing: result))", file: file, line: line)
    }
  }
}
