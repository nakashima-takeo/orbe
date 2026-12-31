import AppKit

@testable import Orbe

extension WindowController {
  convenience init(
    window: OrbeWindow = OrbeWindow(),
    harnessResumeConnector: SessionController.HarnessResumeConnector? = nil,
    terminals: any TabTerminals = TabTerminalsFactory.make(), presentsUI: Bool = true
  ) {
    self.init(
      session: SessionController(
        terminals: terminals, harnessResumeConnector: harnessResumeConnector),
      window: window, presentsUI: presentsUI)
  }
}
