import AppKit
import Sparkle

extension UpdateState.ReadyInfo {
  init(_ item: SUAppcastItem) {
    self.init(
      version: item.displayVersionString, notes: item.itemDescription, date: item.date,
      size: item.contentLength)
  }
}

final class UpdateUserDriver: NSObject, SPUUserDriver {
  private let state: UpdateState
  private var pendingInstallReply: ((SPUUserUpdateChoice) -> Void)?
  var installRequested = false
  private var pendingReadyInfo: UpdateState.ReadyInfo?
  private var retryTerminationHandler: (() -> Void)?

  init(state: UpdateState) {
    self.state = state
  }

  var hasPendingInstallReply: Bool { pendingInstallReply != nil }

  var hasRetryTermination: Bool { retryTerminationHandler != nil }

  func consumePendingInstallReply() {
    guard let reply = pendingInstallReply else { return }
    pendingInstallReply = nil
    reply(.install)
  }

  func retryTermination() {
    retryTerminationHandler?()
  }

  func show(
    _ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void
  ) {
    reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
  }

  func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
    state.beginCheck()
  }

  func showUpdateFound(
    with appcastItem: SUAppcastItem, state updateState: SPUUserUpdateState,
    reply: @escaping (SPUUserUpdateChoice) -> Void
  ) {
    let info = UpdateState.ReadyInfo(appcastItem)
    pendingReadyInfo = info
    switch updateState.stage {
    case .installing:
      state.markReady(info)
      if installRequested {
        installRequested = false
        reply(.install)
      } else {
        reply(.dismiss)
      }
    case .downloaded, .notDownloaded:
      if updateState.stage == .notDownloaded, !updateState.userInitiated, !state.autoDownload {
        reply(.dismiss)
      } else {
        reply(.install)
      }
    @unknown default:
      reply(.dismiss)
    }
  }

  func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
  }

  func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

  func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
    state.markUpToDate()
    acknowledgement()
  }

  func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
    state.fail(message: error.localizedDescription)
    acknowledgement()
  }

  func showDownloadInitiated(cancellation: @escaping () -> Void) {
    state.beginDownload(version: pendingReadyInfo?.version)
  }

  func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
    state.setExpectedLength(expectedContentLength)
  }

  func showDownloadDidReceiveData(ofLength length: UInt64) {
    state.receiveData(length: length)
  }

  func showDownloadDidStartExtractingUpdate() {}

  func showExtractionReceivedProgress(_ progress: Double) {}

  func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
    if let info = pendingReadyInfo { state.markReady(info) }
    if installRequested {
      installRequested = false
      reply(.install)
    } else if state.autoInstallOnQuit {
      reply(.dismiss)
    } else {
      pendingInstallReply = reply
    }
  }

  func showInstallingUpdate(
    withApplicationTerminated applicationTerminated: Bool,
    retryTerminatingApplication: @escaping () -> Void
  ) {
    retryTerminationHandler = applicationTerminated ? nil : retryTerminatingApplication
  }

  func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
    acknowledgement()
  }

  func dismissUpdateInstallation() {
    pendingInstallReply = nil
    retryTerminationHandler = nil
    installRequested = false
    state.settleTransientPhase()
  }
}
