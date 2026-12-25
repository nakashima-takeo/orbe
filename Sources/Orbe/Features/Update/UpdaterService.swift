import AppKit
import OrbePaths
import Sparkle

final class UpdaterService: NSObject {
  let state: UpdateState
  let driver: UpdateUserDriver
  private var updater: SPUUpdater!
  private(set) var started = false
  private var immediateInstallHandler: (() -> Void)?
  private var canCheckObservation: NSKeyValueObservation?
  var pendingRestart = false

  private static let autoInstallOnQuitKey = "OrbeUpdateAutoInstallOnQuit"
  private static let autoDownloadKey = "OrbeUpdateAutoDownload"

  override init() {
    let state = UpdateState(
      currentVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
        as? String ?? "0")
    self.state = state
    driver = UpdateUserDriver(state: state)
    super.init()
    updater = SPUUpdater(
      hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)

    let defaults = UserDefaults.standard
    state.autoCheck = updater.automaticallyChecksForUpdates
    state.autoDownload = defaults.object(forKey: Self.autoDownloadKey) as? Bool ?? true
    state.autoInstallOnQuit = defaults.object(forKey: Self.autoInstallOnQuitKey) as? Bool ?? true
    syncAutomaticDownloads()

    state.onAutoCheckChange = { [weak self] on in
      self?.updater.automaticallyChecksForUpdates = on
    }
    state.onAutoDownloadChange = { [weak self] on in
      UserDefaults.standard.set(on, forKey: Self.autoDownloadKey)
      self?.syncAutomaticDownloads()
    }
    state.onAutoInstallChange = { [weak self] on in
      UserDefaults.standard.set(on, forKey: Self.autoInstallOnQuitKey)
      self?.syncAutomaticDownloads()
    }
    state.onCheckNow = { [weak self] in self?.checkForUpdates() }
    state.onRestartNow = { [weak self] in self?.installAndRelaunch() }

    canCheckObservation = updater.observe(
      \.canCheckForUpdates, options: [.initial, .new]
    ) { [weak self] _, _ in
      DispatchQueue.main.async { self?.updaterAvailabilityDidChange() }
    }
  }

  func updaterAvailabilityDidChange() {
    syncCanCheckNow()
    drainPendingRestart()
  }

  private var currentAvailability: UpdateState.CheckAvailability {
    .resolve(started: started, updaterCanCheck: updater.canCheckForUpdates)
  }

  private func syncCanCheckNow() {
    state.setCheckAvailability(currentAvailability)
  }

  private func drainPendingRestart() {
    guard pendingRestart else { return }
    pendingRestart = false
    installAndRelaunch()
  }

  private func syncAutomaticDownloads() {
    updater.automaticallyDownloadsUpdates = state.autoDownload && state.autoInstallOnQuit
  }

  func startIfPermitted() {
    defer { syncCanCheckNow() }
    guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
    if OrbePaths.channel == .dev {
      guard UserDefaults.standard.string(forKey: "SUFeedURL") != nil else { return }
    }
    do {
      try updater.start()
      started = true
      state.seedLastCheck(updater.lastUpdateCheckDate)
    } catch {
      state.fail(message: error.localizedDescription)
    }
  }

  func checkForUpdates() {
    guard currentAvailability == .available else { return }
    updater.checkForUpdates()
  }

  func installAndRelaunch() {
    let landing = RestartLanding.resolve(
      hasRetryTermination: driver.hasRetryTermination,
      hasImmediateInstall: immediateInstallHandler != nil,
      hasPendingInstallReply: driver.hasPendingInstallReply,
      availability: currentAvailability)
    switch landing {
    case .retryTermination:
      driver.retryTermination()
    case .immediateInstall:
      immediateInstallHandler?()
    case .pendingInstallReply:
      driver.consumePendingInstallReply()
    case .resumeCheck:
      driver.installRequested = true
      updater.checkForUpdates()
    case .hold:
      pendingRestart = true
    case .inactive:
      break
    }
  }
}

extension UpdaterService {
  enum RestartLanding: Equatable {
    case retryTermination
    case immediateInstall
    case pendingInstallReply
    case resumeCheck
    case hold
    case inactive

    static func resolve(
      hasRetryTermination: Bool, hasImmediateInstall: Bool, hasPendingInstallReply: Bool,
      availability: UpdateState.CheckAvailability
    ) -> RestartLanding {
      if hasRetryTermination { return .retryTermination }
      if hasImmediateInstall { return .immediateInstall }
      switch availability {
      case .unavailable: return .inactive
      case .available: return hasPendingInstallReply ? .pendingInstallReply : .resumeCheck
      case .busy: return hasPendingInstallReply ? .pendingInstallReply : .hold
      }
    }
  }
}

extension UpdaterService: SPUUpdaterDelegate {
  func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
    state.markUpToDate()
  }

  func updater(
    _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
    immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
  ) -> Bool {
    state.markReady(UpdateState.ReadyInfo(item))
    self.immediateInstallHandler = immediateInstallHandler
    DispatchQueue.main.async { [weak self] in self?.drainPendingRestart() }
    return true
  }
}
