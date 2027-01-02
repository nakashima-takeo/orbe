import Foundation

extension RemoteAccessSubpaletteController {
  private static let connectingLimit: TimeInterval = 60
  // 新しい workers.dev の名前は、使えるようになるまで数分かかる。
  private static let newSubdomainLimit: TimeInterval = 5 * 60

  var keepsDevices: Bool { access.contents?.route == .tailscale }

  var otherRoute: RemoteRoute { access.contents?.route == .relay ? .tailscale : .relay }

  var needsManualRevocation: Bool { installer?.needsManualRevocation == true }

  var alternative: RemoteRoute? {
    guard case .registration(let route, let origin) = page, access.offersRelay,
      access.contents?.route == nil
    else { return nil }
    switch route {
    case .tailscale: return .relay
    case .relay: return origin == .list ? .tailscale : nil
    }
  }

  var banner: [String] {
    [
      placement.map { text(of: $0) },
      hasChangedRoute ? l10n.string(.settingsRouteRescanNote) : nil,
    ].compactMap(\.self)
  }

  private func text(of placement: RelayInstaller.Placement) -> String {
    switch placement.kind {
    case .new: installedText
    case .updated: l10n.string(.settingsRelayUpdated)
    case .replacement: keepsDevices ? installedText : l10n.string(.settingsRelayReplaced)
    case .moved: l10n.string(keepsDevices ? .settingsRelayUpdated : .settingsRelayMoved)
    }
  }

  private var installedText: String {
    l10n.format(.settingsRelayInstalled, access.relay?.account.name ?? "")
  }

  func handleRoute(_ row: RemoteAccessRows.Kind) {
    switch row {
    case .renew:
      if case .registration(let route, let origin) = page { register(by: route, from: origin) }
    case .registerBy(let route):
      if case .registration(_, let origin) = page {
        register(by: route, from: origin)
      } else {
        register(by: route, from: .choice)
      }
    case .route:
      if access.devices.isEmpty {
        changeRoute(to: otherRoute)
      } else {
        show(.change, selecting: .changeRoute(otherRoute))
      }
    case .changeRoute(let route): changeRoute(to: route)
    default: break
    }
  }

  func handleRelay(_ row: RemoteAccessRows.Kind) {
    switch row {
    case .relay: show(.relay, selecting: .reinstallRelay)
    case .reinstallRelay: startJob(.reinstall)
    case .deleteRelay: startJob(.uninstall)
    case .retrySetup:
      guard let failure = job.setupFailure else { return }
      startJob(access.relay == nil ? .install : failure.operation)
    case .forgetRelay:
      installer?.leave()
      // 保存の失敗は、RemoteAccess が覚え、一覧に出る。
      try? access.removeRelay()
      show(.list, selecting: .register)
    case .reopenBrowser: installer?.reopenPage()
    case .openConnectedApplications: RelayInstaller.connectedApplications.map(ExternalOpener.open)
    default: break
    }
  }

  func chooseRoute() {
    guard choice != .ask, case .use(let route) = access.routeChoice else {
      return show(.choice, selecting: .registerBy(.tailscale))
    }
    register(by: route, from: .list)
  }

  private func register(by route: RemoteRoute, from origin: Origin) {
    guard route == .tailscale || !isUninstalling else {
      return show(.relay, selecting: .reinstallRelay)
    }
    access.offerRegistration(by: route)
    switch route {
    case .tailscale:
      installer?.leave()
      placement = nil
    case .relay: prepareRelay()
    }
    show(.registration(by: route, from: origin), selecting: .copy)
  }

  private func changeRoute(to route: RemoteRoute) {
    guard route == .tailscale || !isUninstalling else {
      return show(.relay, selecting: .reinstallRelay)
    }
    guard route == .tailscale || access.relay != nil || access.devices.isEmpty else {
      prepareRelay()
      return show(.registration(by: .relay, from: .change), selecting: .reopenBrowser)
    }
    applyRoute(route)
  }

  private func applyRoute(_ route: RemoteRoute) {
    do {
      try access.changeRoute(to: route)
    } catch {
      if page != .list { show(.change, selecting: .changeRoute(route)) }
      errorMessage = l10n.format(.settingsRemoteAccessNotSaved, error.localizedDescription)
      return rebuildKeepingSelection()
    }
    guard access.registration != nil else { return show(.list, selecting: .route) }
    hasChangedRoute = true
    show(.registration(by: route, from: .list), selecting: .copy)
  }

  private var isUninstalling: Bool {
    if case .running(.uninstall, _) = job { true } else { false }
  }

  private func prepareRelay() {
    if access.relay == nil {
      startJob(.install)
    } else if case .failed = job {
      installer?.leave()
    }
  }

  private func startJob(_ operation: RelayInstaller.Operation) {
    notice = ""
    installer?.start(operation, for: access, language: l10n.language)
  }

  func settleRelayJob() {
    guard let installer, case .done(let outcome) = installer.state else { return }
    installer.leave()
    switch (page, outcome) {
    case (.registration(by: .relay, let origin), .placed(let placement)):
      self.placement = placement
      if origin == .change { return applyRoute(.relay) }
      if access.registration == nil { access.offerRegistration(by: .relay) }
    case (.relay, .placed(let placement)) where needsCode(placement):
      self.placement = placement
      access.offerRegistration(by: .relay)
      show(.registration(by: .relay, from: .list), selecting: .copy)
    case (_, .placed(let placement)):
      if placement.kind == .new { self.placement = placement }
      notice = text(of: placement)
    case (.relay, .uninstalled):
      show(.list, selecting: .register, notice: l10n.string(.settingsRelayDeleted))
    case (_, .uninstalled): notice = l10n.string(.settingsRelayDeleted)
    }
  }

  private func needsCode(_ placement: RelayInstaller.Placement) -> Bool {
    switch placement.kind {
    case .new, .updated: false
    case .replacement, .moved: !keepsDevices && access.canRegister
    }
  }

  func watchOverdue() -> Bool {
    cancelOverdue()
    guard case .preparing(let preparation) = access.registration,
      let start = preparation.waitingSince
    else { return false }
    let limit =
      placement?.isSubdomainNew == true ? Self.newSubdomainLimit : Self.connectingLimit
    guard access.clock.now() < start + limit else { return true }
    cancelOverdue = access.clock.schedule(start + limit, .main) { [weak self] in
      MainActor.assumeIsolated { self?.rebuildKeepingSelection() }
    }
    return false
  }
}
