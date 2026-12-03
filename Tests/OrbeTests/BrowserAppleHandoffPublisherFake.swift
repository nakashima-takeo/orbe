import Foundation

@testable import Orbe

/// テスト隔離・検証用のインメモリフェイク。OS 側 Handoff へ一切触れず履歴のみ記録する。
@MainActor
final class BrowserAppleHandoffPublisherFake: BrowserAppleHandoffPublishing {
  private(set) var currentPayload: BrowserAppleHandoffActivityPayload?
  private(set) var history: [BrowserAppleHandoffActivityPayload?] = []
  private(set) var invalidateCount = 0

  func update(_ payload: BrowserAppleHandoffActivityPayload?) {
    currentPayload = payload
    history.append(payload)
  }

  func invalidate() {
    currentPayload = nil
    invalidateCount += 1
  }
}
