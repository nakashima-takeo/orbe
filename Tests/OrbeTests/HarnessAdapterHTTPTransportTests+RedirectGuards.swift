import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessAdapterHTTPTransferDelegate.willPerformHTTPRedirection` の
/// キャンセル済み・先行拒否済み・完了済みガード（非追跡・先行エラー非上書き）を守る。
extension HarnessAdapterHTTPTransportTests {
  /// キャンセル後・先行拒否後・完了後に到達したリダイレクトはいずれも追跡せず（`nil`）、
  /// `.cancelled` や先行拒否エラーを後続のリダイレクト失敗で上書きしない。
  func testRedirectDelegateGuardsAfterCancelRejectionAndCompletion() throws {
    let origin = URL(string: "https://origin.example/start.zip")!
    let insecure = URL(string: "http://evil.example/downgrade.zip")!
    let validNext = URL(string: "https://next.example/ok.zip")!
    let dummySession = URLSession(configuration: .ephemeral)
    defer { dummySession.invalidateAndCancel() }
    let dummyTask = dummySession.dataTask(with: origin)
    let redirResponse = HTTPURLResponse(
      url: origin, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: nil)!

    // 1. キャンセル後の非 HTTPS リダイレクトで .cancelled が .insecureURL に上書きされない。
    let (cancelledDelegate, cancelledOutcome) = startHeldMemoryDelegate(url: origin)
    cancelledDelegate.cancelFromTask()
    XCTAssertNil(
      invokeRedirect(
        cancelledDelegate, session: dummySession, task: dummyTask,
        response: redirResponse, nextURL: insecure))
    cancelledDelegate.urlSession(
      dummySession, task: dummyTask, didCompleteWithError: URLError(.cancelled))
    pumpMain(until: { cancelledOutcome.get() != nil }, "キャンセル済み delegate 完了待ち")
    assertAdapterError(cancelledOutcome.get(), equals: .cancelled)

    // 2. 先行拒否（404）後の正当リダイレクトを追跡せず、先行エラーを保持する。
    let (rejectedDelegate, rejectedOutcome) = startHeldMemoryDelegate(url: origin)
    let resp404 = HTTPURLResponse(
      url: origin, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
    var disposition: URLSession.ResponseDisposition?
    rejectedDelegate.urlSession(dummySession, dataTask: dummyTask, didReceive: resp404) {
      disposition = $0
    }
    XCTAssertEqual(disposition, .cancel)
    XCTAssertNil(
      invokeRedirect(
        rejectedDelegate, session: dummySession, task: dummyTask,
        response: redirResponse, nextURL: validNext))
    rejectedDelegate.urlSession(
      dummySession, task: dummyTask, didCompleteWithError: URLError(.cancelled))
    pumpMain(until: { rejectedOutcome.get() != nil }, "先行拒否 delegate 完了待ち")
    assertAdapterError(rejectedOutcome.get(), equals: .httpError(statusCode: 404))

    // 3. 完了後の正当リダイレクトを追跡しない。
    let (completedDelegate, completedOutcome) = startHeldMemoryDelegate(url: origin)
    completedDelegate.urlSession(dummySession, task: dummyTask, didCompleteWithError: nil)
    pumpMain(until: { completedOutcome.get() != nil }, "完了済み delegate 完了待ち")
    XCTAssertNil(
      invokeRedirect(
        completedDelegate, session: dummySession, task: dummyTask,
        response: redirResponse, nextURL: validNext))
  }

  private func startHeldMemoryDelegate(url: URL) -> (
    HarnessAdapterHTTPTransferDelegate,
    LockedBox<Result<URLSessionHarnessAdapterHTTPTransport.TransferResult, Error>?>
  ) {
    let delegate = HarnessAdapterHTTPTransferDelegate(
      mode: .memory, maxBytes: 64, redirectLimit: 2, requestTimeout: 5)
    let config = URLSessionHarnessAdapterHTTPTransport.makeEphemeralConfiguration(
      requestTimeout: 5, resourceTimeout: 5)
    config.protocolClasses = [SilentHoldURLProtocol.self]
    let started = LockedBox(false)
    SilentHoldURLProtocol.onStart.set { started.set(true) }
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
    pumpMain(until: { started.get() }, "hold delegate 開始待ち")
    SilentHoldURLProtocol.onStart.set(nil)
    return (delegate, outcome)
  }

  private func invokeRedirect(
    _ delegate: HarnessAdapterHTTPTransferDelegate,
    session: URLSession,
    task: URLSessionTask,
    response: HTTPURLResponse,
    nextURL: URL
  ) -> URLRequest? {
    var result: URLRequest?
    var called = false
    delegate.urlSession(
      session, task: task, willPerformHTTPRedirection: response,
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

private final class SilentHoldURLProtocol: URLProtocol, @unchecked Sendable {
  static let onStart = LockedBox<(() -> Void)?>(nil)
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() { Self.onStart.get()?() }
  override func stopLoading() {}
}
