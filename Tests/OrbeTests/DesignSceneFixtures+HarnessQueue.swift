import Foundation

@testable import Orbe

extension HarnessQueuedInput {
  init(_ shown: String, isSendNowTarget: Bool = true) {
    self.init(id: UUID(), shown: shown, isSendNowTarget: isSendNowTarget)
  }
}
