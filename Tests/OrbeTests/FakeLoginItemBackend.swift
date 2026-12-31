import Foundation
import OrbeTestSupport

@testable import Orbe

final class FakeLoginItemBackend: LoginItemBackend {
  let queue = DispatchQueue(label: "dev.orbe.login-item.test")
  var statusAfterRegister: LoginItem.Status? = .on
  var statusAfterUnregister: LoginItem.Status? = .off
  var registerError: Error?
  private(set) var registerCount = 0
  private(set) var unregisterCount = 0
  private(set) var openSystemSettingsCount = 0
  private(set) var excludeCount = 0
  private(set) var mainThreadRequestCount = 0
  private var registration: LoginItem.Status

  init(status: LoginItem.Status) { registration = status }

  var status: LoginItem.Status {
    get {
      countRequest()
      return registration
    }
    set { registration = newValue }
  }

  func register() throws {
    countRequest()
    registerCount += 1
    try change(to: statusAfterRegister)
    if let registerError { throw registerError }
  }

  func unregister() throws {
    countRequest()
    unregisterCount += 1
    try change(to: statusAfterUnregister)
  }

  func openSystemSettings() { openSystemSettingsCount += 1 }

  func excludeFromReopeningAtLogin() { excludeCount += 1 }

  func waitForResults(file: StaticString = #filePath, line: UInt = #line) {
    queue.sync {}
    nextTurn(file: file, line: line)
  }

  private func countRequest() {
    if Thread.isMainThread { mainThreadRequestCount += 1 }
  }

  private func change(to next: LoginItem.Status?) throws {
    guard let next else { throw CocoaError(.featureUnsupported) }
    registration = next
  }
}
