import AppKit
import OrbePaths
import Sparkle

protocol UpdateBackend: AnyObject {
  var automaticallyChecksForUpdates: Bool { get set }
  var automaticallyDownloadsUpdates: Bool { get set }
  var canCheckForUpdates: Bool { get }
  var lastUpdateCheckDate: Date? { get }
  func observeCanCheckForUpdates(_ onChange: @escaping () -> Void) -> AnyObject
  func start() throws
  func checkForUpdates()
}

final class SparkleUpdateBackend: UpdateBackend {
  private let updater: SPUUpdater

  init(userDriver: UpdateUserDriver, delegate: any SPUUpdaterDelegate) {
    updater = SPUUpdater(
      hostBundle: .main, applicationBundle: .main, userDriver: userDriver, delegate: delegate)
  }

  var automaticallyChecksForUpdates: Bool {
    get { updater.automaticallyChecksForUpdates }
    set { updater.automaticallyChecksForUpdates = newValue }
  }

  var automaticallyDownloadsUpdates: Bool {
    get { updater.automaticallyDownloadsUpdates }
    set { updater.automaticallyDownloadsUpdates = newValue }
  }

  var canCheckForUpdates: Bool { updater.canCheckForUpdates }

  var lastUpdateCheckDate: Date? { updater.lastUpdateCheckDate }

  func observeCanCheckForUpdates(_ onChange: @escaping () -> Void) -> AnyObject {
    updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { _, _ in
      onChange()
    }
  }

  func start() throws {
    try updater.start()
  }

  func checkForUpdates() {
    updater.checkForUpdates()
  }
}

enum UpdateBackendFactory {
  nonisolated(unsafe) static var makeOverride:
    ((UpdateUserDriver, any SPUUpdaterDelegate) -> any UpdateBackend)?

  static func make(
    userDriver: UpdateUserDriver, delegate: any SPUUpdaterDelegate
  ) -> any UpdateBackend {
    makeOverride?(userDriver, delegate)
      ?? SparkleUpdateBackend(userDriver: userDriver, delegate: delegate)
  }
}

final class UpdaterService: NSObject {
  let state: UpdateState
  let driver: UpdateUserDriver
  private let preferences: any PreferenceStoring
  private var backend: (any UpdateBackend)!
  private(set) var started = false
  private var immediateInstallHandler: (() -> Void)?
  private var canCheckObservation: AnyObject?
  var pendingRestart = false

  private static let autoInstallOnQuitKey = "OrbeUpdateAutoInstallOnQuit"
  private static let autoDownloadKey = "OrbeUpdateAutoDownload"

  init(
    preferences: any PreferenceStoring = AppPreferences.current,
    makeBackend: (UpdateUserDriver, any SPUUpdaterDelegate) -> any UpdateBackend =
      UpdateBackendFactory.make
  ) {
    self.preferences = preferences
    let state = UpdateState(
      currentVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
        as? String ?? "0")
    self.state = state
    driver = UpdateUserDriver(state: state)
    super.init()
    backend = makeBackend(driver, self)

    state.autoCheck = backend.automaticallyChecksForUpdates
    state.autoDownload = preferences.bool(forKey: Self.autoDownloadKey) ?? true
    state.autoInstallOnQuit = preferences.bool(forKey: Self.autoInstallOnQuitKey) ?? true
    syncAutomaticDownloads()

    state.onAutoCheckChange = { [weak self] on in
      self?.backend.automaticallyChecksForUpdates = on
    }
    state.onAutoDownloadChange = { [weak self] on in
      self?.preferences.set(on, forKey: Self.autoDownloadKey)
      self?.syncAutomaticDownloads()
    }
    state.onAutoInstallChange = { [weak self] on in
      self?.preferences.set(on, forKey: Self.autoInstallOnQuitKey)
      self?.syncAutomaticDownloads()
    }
    state.onCheckNow = { [weak self] in self?.checkForUpdates() }
    state.onRestartNow = { [weak self] in self?.installAndRelaunch() }

    canCheckObservation = backend.observeCanCheckForUpdates { [weak self] in
      DispatchQueue.main.async { self?.updaterAvailabilityDidChange() }
    }
  }

  func updaterAvailabilityDidChange() {
    syncCanCheckNow()
    drainPendingRestart()
  }

  private var currentAvailability: UpdateState.CheckAvailability {
    .resolve(started: started, updaterCanCheck: backend.canCheckForUpdates)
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
    backend.automaticallyDownloadsUpdates = state.autoDownload && state.autoInstallOnQuit
  }

  func startIfPermitted() {
    defer { syncCanCheckNow() }
    guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
    if OrbePaths.channel == .dev {
      guard preferences.string(forKey: "SUFeedURL") != nil else { return }
    }
    do {
      try backend.start()
      started = true
      state.seedLastCheck(backend.lastUpdateCheckDate)
    } catch {
      state.fail(message: error.localizedDescription)
    }
  }

  func checkForUpdates() {
    guard currentAvailability == .available else { return }
    backend.checkForUpdates()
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
      backend.checkForUpdates()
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
