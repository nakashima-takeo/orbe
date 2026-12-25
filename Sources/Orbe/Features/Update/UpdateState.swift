import Foundation
import Observation

@Observable final class UpdateState {
  enum Phase: Equatable {
    case idle
    case checking
    case downloading(received: UInt64, total: UInt64)
    case upToDate
    case failed(message: String)
    case readyToRestart
  }

  enum CheckAvailability: Equatable {
    case available
    case busy
    case unavailable

    static func resolve(started: Bool, updaterCanCheck: Bool) -> CheckAvailability {
      guard started else { return .unavailable }
      return updaterCanCheck ? .available : .busy
    }
  }

  struct ReadyInfo: Equatable {
    var version: String
    var notes: String?
    var date: Date?
    var size: UInt64
  }

  private(set) var phase: Phase = .idle
  private(set) var ready: ReadyInfo?
  private(set) var downloadVersion: String?
  private(set) var lastCheck: Date?
  private(set) var toastVisible = false
  private var toastShownVersion: String?
  private(set) var checkAvailability: CheckAvailability = .available
  var canCheckNow: Bool { checkAvailability == .available }

  let currentVersion: String

  var autoCheck = true {
    didSet { if autoCheck != oldValue { onAutoCheckChange(autoCheck) } }
  }
  var autoDownload = true {
    didSet { if autoDownload != oldValue { onAutoDownloadChange(autoDownload) } }
  }
  var autoInstallOnQuit = true {
    didSet { if autoInstallOnQuit != oldValue { onAutoInstallChange(autoInstallOnQuit) } }
  }

  var onAutoCheckChange: (Bool) -> Void = { _ in }
  var onAutoDownloadChange: (Bool) -> Void = { _ in }
  var onAutoInstallChange: (Bool) -> Void = { _ in }
  var onCheckNow: () -> Void = {}
  var onRestartNow: () -> Void = {}
  var onShowChanges: () -> Void = {}
  var onCloseChanges: () -> Void = {}

  var changesFocusToken = 0
  func focusChanges() { changesFocusToken &+= 1 }

  init(currentVersion: String) {
    self.currentVersion = currentVersion
  }

  func beginCheck() { phase = .checking }

  func setCheckAvailability(_ availability: CheckAvailability) {
    checkAvailability = availability
  }

  func beginDownload(version: String? = nil) {
    downloadVersion = version
    phase = .downloading(received: 0, total: 0)
  }

  func setExpectedLength(_ total: UInt64) {
    if case .downloading(let received, _) = phase {
      phase = .downloading(received: received, total: total)
    } else {
      phase = .downloading(received: 0, total: total)
    }
  }

  func receiveData(length: UInt64) {
    guard case .downloading(let received, let total) = phase else { return }
    let next = received + length
    phase = .downloading(received: total > 0 ? min(next, total) : next, total: total)
  }

  func markUpToDate(at date: Date = Date()) {
    phase = .upToDate
    lastCheck = date
  }

  func fail(message: String, at date: Date = Date()) {
    phase = .failed(message: message)
    lastCheck = date
  }

  func markReady(_ info: ReadyInfo, at date: Date = Date()) {
    ready = info
    phase = .readyToRestart
    lastCheck = date
    if toastShownVersion != info.version {
      toastShownVersion = info.version
      toastVisible = true
    }
  }

  func dismissToast() { toastVisible = false }

  func settleTransientPhase() {
    switch phase {
    case .checking, .downloading:
      phase = ready != nil ? .readyToRestart : .idle
    case .idle, .upToDate, .failed, .readyToRestart:
      break
    }
  }

  func seedLastCheck(_ date: Date?) {
    if lastCheck == nil { lastCheck = date }
  }
}
