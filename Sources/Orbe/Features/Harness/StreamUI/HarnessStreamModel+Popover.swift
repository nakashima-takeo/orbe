import Foundation

extension HarnessStreamModel {
  var usageTarget: HarnessUsageTarget { .fromStream(self) }

  func openUsagePopover() {
    guard usageStore != nil else { return }
    actions.onOpenUsagePopover()
  }

  var transientHandoffBanner: HarnessStreamBanner? {
    transientHandoffError.map {
      HarnessStreamBanner(
        tone: .danger, isConnecting: false, message: .raw($0),
        primaryAction: nil, secondaryActions: [], dismissAction: .dismissTransientError)
    }
  }

  func presentTransientHandoffError(_ reason: String) {
    let before = captureRuntimeSyncBefore()
    transientHandoffError = HarnessTextSanitizer.sanitizeErrorMessage(
      reason, fallback: localization.string(.harnessModelPaletteErrorFallback))
    finishRuntimeSync(from: before)
  }

  func clearTransientHandoffError() {
    guard transientHandoffError != nil else { return }
    let before = captureRuntimeSyncBefore()
    transientHandoffError = nil
    finishRuntimeSync(from: before)
  }
}
