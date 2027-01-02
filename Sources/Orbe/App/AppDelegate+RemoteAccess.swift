import AppKit

extension AppDelegate {
  @MainActor
  func openToDevices() {
    let installer = RelayInstaller.forThisApp()
    guard let access = RemoteAccess.forThisMac(offersRelay: installer != nil),
      let keys = PushKeyStore.forThisMac()
    else { return }
    installer?.onChange = { [weak access] in access?.notify() }
    installer?.bringToFront = { [weak windowController] in
      windowController?.window.bringToFront()
    }
    windowController.remoteAccess = access
    windowController.relayInstaller = installer
    windowController.pushKeys = keys
    windowController.session.connect(access)
    pushSender = PushSender(session: windowController.session, access: access, keys: keys)
    let notifications = NSWorkspace.shared.notificationCenter
    notifications.addObserver(
      self, selector: #selector(willSleepRemoteAccess), name: NSWorkspace.willSleepNotification,
      object: nil)
    notifications.addObserver(
      self, selector: #selector(didWakeRemoteAccess), name: NSWorkspace.didWakeNotification,
      object: nil)
  }

  @objc private func willSleepRemoteAccess() {
    MainActor.assumeIsolated { windowController.remoteAccess?.willSleep() }
  }

  @objc private func didWakeRemoteAccess() {
    MainActor.assumeIsolated { windowController.remoteAccess?.didWake() }
  }
}
