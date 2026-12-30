import AppKit
import ServiceManagement

protocol LoginItemBackend: AnyObject {
  var status: LoginItem.Status { get }
  func register() throws
  func unregister() throws
  func openSystemSettings()
  func excludeFromReopeningAtLogin()
}

enum LoginItemEligibility {
  static func isEligible(
    appURL: URL?, isIsolated: Bool,
    applicationFolders: [URL] = FileManager.default.urls(
      for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
  ) -> Bool {
    guard !isIsolated, let app = appURL?.resolvingSymlinksInPath(), app.pathExtension == "app"
    else { return false }
    return applicationFolders.contains {
      app.pathComponents.starts(with: $0.resolvingSymlinksInPath().pathComponents)
    }
  }
}

final class SystemLoginItemBackend: LoginItemBackend {
  private var service: SMAppService { .mainApp }

  // 状態を読むだけでも、ログイン時に起動する対象が、読んだ Orbe の場所に替わりうる。
  init?() {
    guard
      LoginItemEligibility.isEligible(
        appURL: NSRunningApplication.current.bundleURL, isIsolated: StateDir.isIsolated)
    else { return nil }
  }

  var status: LoginItem.Status {
    switch service.status {
    case .enabled: .on
    case .requiresApproval: .disabledInSystemSettings
    case .notRegistered, .notFound: .off
    @unknown default: .off
    }
  }

  func register() throws { try service.register() }

  func unregister() throws { try service.unregister() }

  func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

  func excludeFromReopeningAtLogin() {
    MainActor.assumeIsolated { NSApp.disableRelaunchOnLogin() }
  }
}
