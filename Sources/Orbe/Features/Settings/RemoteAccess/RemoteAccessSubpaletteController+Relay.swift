import Foundation

extension RemoteAccessSubpaletteController {
  private static let connectingLimit: TimeInterval = 60
  // 新しい workers.dev の名前は、使えるようになるまで数分かかる。
  private static let newSubdomainLimit: TimeInterval = 5 * 60

  var keepsDevices: Bool { access.contents?.route == .tailscale }

  var otherRoute: RemoteRoute { access.contents?.route == .relay ? .tailscale : .relay }

  var needsManualRevocation: Bool { installer?.needsManualRevocation == true }

  var banner: [String] {
    [
      placement.flatMap { text(of: $0) },
      hasChangedRoute ? l10n.string(.settingsRouteRescanNote) : nil,
    ].compactMap(\.self)
  }

  var asksToRescan: Bool {
    hasChangedRoute || (placement?.kind == .moved && !access.devices.isEmpty)
  }

  // 終わった後に接続方法が変わっても、その作業で起きたことを伝える。
  private func text(of placement: RelayInstaller.Placement) -> String? {
    let keepsDevices = placement.route == .tailscale
    return switch placement.kind {
    case .new: nil
    case .updated: l10n.string(.settingsRelayUpdated)
    case .replacement: l10n.string(keepsDevices ? .settingsRelayInstalled : .settingsRelayReplaced)
    case .moved: keepsDevices ? l10n.string(.settingsRelayUpdated) : movedText
    }
  }

  private var movedText: String {
    let scan: L10nKey = access.isEnabled ? .settingsRouteRescanNote : .settingsRouteScanLater
    let sentences: [L10nKey] = [.settingsRelayMoved] + (access.devices.isEmpty ? [] : [scan])
    return RemoteAccessRows.joined(sentences.map { l10n.string($0) }, l10n: l10n)
  }

  func handleRoute(_ row: RemoteAccessRows.Kind) {
    switch row {
    case .renew:
      if case .registration(let route, _) = page { register(by: route) }
    case .registerBy(let route): register(by: route)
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
      startJob(failure.operation)
    case .forgetRelay:
      installer?.leave()
      access.removeRelay()
      show(.list, selecting: .relay)
    case .reopenBrowser: installer?.reopenPage()
    case .openConnectedApplications: RelayInstaller.connectedApplications.map(ExternalOpener.open)
    default: break
    }
  }

  func chooseRoute() {
    installer?.leave()
    switch access.routeChoice {
    case .ask: show(.choice, selecting: .registerBy(.relay))
    case .use(let route): register(by: route)
    }
  }

  private func register(by route: RemoteRoute) {
    guard route == .tailscale || !isUninstalling else {
      return show(.relay, selecting: .reinstallRelay)
    }
    access.offerRegistration(by: route)
    switch route {
    case .tailscale: placement = nil
    case .relay: prepareRelay()
    }
    show(.registration(by: route, isChange: false))
  }

  private func changeRoute(to route: RemoteRoute) {
    // 変えた後に作業が終わると、残るはずだった登録が消える。
    guard route == .tailscale || !isReplacingRelay else {
      return show(.relay, selecting: .reinstallRelay)
    }
    guard route == .tailscale || access.relay != nil || access.devices.isEmpty else {
      prepareRelay()
      return show(.registration(by: .relay, isChange: true))
    }
    if route == .relay, !access.devices.isEmpty { prepareRelay() }
    applyRoute(route)
  }

  private func applyRoute(_ route: RemoteRoute) {
    do {
      try access.changeRoute(to: route)
    } catch {
      if page != .list { show(.change, selecting: .changeRoute(route)) }
      errorMessage = l10n.format(.settingsSaveFailed, error.localizedDescription)
      return rebuildKeepingSelection()
    }
    guard access.registration != nil else {
      return show(.list, selecting: .route, notice: access.devices.isEmpty ? "" : changedText)
    }
    hasChangedRoute = true
    show(.registration(by: route, isChange: false))
  }

  private var changedText: String {
    RemoteAccessRows.joined(
      [
        placement.flatMap { text(of: $0) }, l10n.string(.settingsRouteChanged),
        l10n.string(.settingsRouteScanLater),
      ].compactMap(\.self), l10n: l10n)
  }

  private var isUninstalling: Bool {
    if case .running(.uninstall, _) = job { true } else { false }
  }

  private var isReplacingRelay: Bool {
    switch job {
    case .running(.reinstall, _), .running(.uninstall, _): true
    default: false
    }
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
    isCopied = false
    installer?.start(operation, for: access, language: l10n.language)
  }

  // 結果は、出せる画面に来るまで、installer に残す。
  func settleRelayJob() {
    guard let installer, case .done(let outcome) = installer.state, showsResult else { return }
    installer.leave()
    switch (page, outcome) {
    case (.registration(by: .relay, let isChange), .placed(let placement)):
      if placement.kind != .updated { self.placement = placement }
      if isChange { return applyRoute(.relay) }
      if access.registration == nil { access.offerRegistration(by: .relay) }
    case (.relay, .placed(let placement)) where needsCode(placement):
      self.placement = placement
      access.offerRegistration(by: .relay)
      show(.registration(by: .relay, isChange: false))
    case (_, .placed(let placement)):
      if placement.kind == .new { self.placement = placement }
      if let text = text(of: placement) { tell(text) }
    case (_, .uninstalled): tell(l10n.string(.settingsRelayDeleted))
    }
  }

  private var showsResult: Bool {
    switch page {
    case .list, .relay, .registration(by: .relay, _): true
    case .choice, .registration(by: .tailscale, _), .change, .pushKey, .device: false
    }
  }

  private func tell(_ result: String) {
    notice = RemoteAccessRows.joined([notice, result].filter { !$0.isEmpty }, l10n: l10n)
  }

  private func needsCode(_ placement: RelayInstaller.Placement) -> Bool {
    switch placement.kind {
    case .new, .updated: false
    case .replacement, .moved: !keepsDevices && access.isEnabled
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
