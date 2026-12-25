import AppKit

/// ハーネスタブのカード直結ポップオーバー（モデル・承認ポリシー・セッション・詳細 Usage）の提示・ライブ追従と、
/// Stash を含む全種のアンカー更新・離脱時自動閉鎖。
extension WindowController {
  func showHarnessModelPalette(for tab: WorkspaceTab) {
    guard let stream = harnessPopoverStream(for: tab) else { return }
    let palette: HarnessModelPaletteModel? = MainActor.assumeIsolated {
      guard stream.canCompose, !stream.hasActiveInquiry,
        let target = makeHarnessModelTarget(stream: stream, tab: tab),
        let p = HarnessModelPaletteModel(
          workspaceId: current.id, tabId: tab.id, target: target, localization: localization)
      else { return nil }
      p.onDismiss = { [weak self, weak p] in
        guard let self, let p, self.model.harnessModelPalette === p else { return }
        self.dismissPalette()
      }
      p.isFront = { [weak self, weak p] in
        guard let self, let p else { return false }
        return self.model.harnessModelPalette === p
      }
      p.makeDetachedResultRoute = { [weak self, weak tab, weak stream] in
        let generation = stream?.interruptGeneration
        return { [weak self, weak tab, weak stream] result in
          guard let self, let tab else { return }
          self.routeDetachedModelResult(result, tab: tab, stream: stream, generation: generation)
        }
      }
      target.usageStore?.refreshIfStale()
      return p
    }
    guard let palette else { return }
    model.harnessModelPalette = palette
    presentHarnessPopover(.harnessModelPalette, stream: stream) { palette.focus() }
  }

  /// モデルポップオーバーの接続口。ドラフトは開く前に最新の設定とアダプタ診断を構成へ反映する
  /// （初回失敗中は CLI と失敗を保ち、環境だけを更新する）。
  @MainActor
  private func makeHarnessModelTarget(
    stream: HarnessStreamModel,
    tab: WorkspaceTab
  ) -> HarnessModelPaletteTarget? {
    let settings: () -> EffectiveSettings = { [weak self, weak tab] in
      guard let self, let tab else { return EffectiveSettings(SettingsLayer()) }
      return self.harnessTabSettings(for: tab)
    }
    let openAdapterSettings: (HarnessAgentKind) -> Void = { [weak self, weak tab] kind in
      self?.openHarnessAdapterSettings(focusing: kind, sourceTab: tab)
    }
    if let hub = stream.liveHub {
      return .live(
        stream: stream, hub: hub, runtime: harnessRuntime, settings: settings,
        openAdapterSettings: openAdapterSettings)
    }
    guard let body = stream.boundBody else { return nil }
    let latestSettings = settings()
    let initialCatalog = harnessRuntime.modelCatalog(settings: latestSettings)
    let inspection = HarnessWorkspaceInspection.make(
      settings: latestSettings,
      workspaceId: store.workspaceIndex(of: tab).map { workspaces[$0].id },
      runtime: harnessRuntime, adapterStatuses: initialCatalog.adapterStatuses)
    body.updateDraftEnvironment(inspection.environment) { draft, failure in
      if failure == nil { draft.fillUnresolvedKind(from: inspection.makeInitialDraft()) }
      return failure
    }
    return .draft(
      stream: stream, runtime: harnessRuntime, initialCatalog: initialCatalog,
      settings: settings, openAdapterSettings: openAdapterSettings)
  }

  func showHarnessApprovalPolicyPalette(for tab: WorkspaceTab) {
    guard let stream = harnessPopoverStream(for: tab) else { return }
    let palette: HarnessApprovalPolicyPaletteModel? = MainActor.assumeIsolated {
      guard stream.canCompose, !stream.hasActiveInquiry else { return nil }
      let target: HarnessApprovalPolicyPaletteTarget =
        stream.liveHub.map { .live(stream: stream, hub: $0) } ?? .draft(stream: stream)
      guard
        let p = HarnessApprovalPolicyPaletteModel(
          workspaceId: current.id, tabId: tab.id, target: target, localization: localization)
      else { return nil }
      p.onDismiss = { [weak self, weak p] in
        guard let self, let p, self.model.harnessApprovalPolicyPalette === p else { return }
        self.dismissPalette()
      }
      return p
    }
    guard let palette else { return }
    model.harnessApprovalPolicyPalette = palette
    presentHarnessPopover(.harnessApprovalPolicyPalette, stream: stream) { palette.focus() }
  }

  func showHarnessSessionsPalette(for tab: WorkspaceTab) {
    guard let stream = harnessPopoverStream(for: tab) else { return }
    let palette: HarnessSessionsPaletteModel? = MainActor.assumeIsolated {
      guard !stream.hasActiveInquiry else { return nil }
      let p = HarnessSessionsPaletteModel(
        workspaceId: current.id, tabId: tab.id, snapshot: sessionsSnapshot(of: stream))
      p.onSelectSession = { [weak stream] target in
        MainActor.assumeIsolated { stream?.inspectSession(target) }
      }
      p.onDismiss = { [weak self, weak p] in
        guard let self, let p, self.model.harnessSessionsPalette === p else { return }
        self.dismissPalette()
      }
      return p
    }
    guard let palette else { return }
    model.harnessSessionsPalette = palette
    presentHarnessPopover(.harnessSessionsPalette, stream: stream) { palette.focus() }
  }

  func showHarnessUsagePopover(for tab: WorkspaceTab) {
    guard let stream = harnessPopoverStream(for: tab) else { return }
    let popover: HarnessUsagePopoverModel = MainActor.assumeIsolated {
      let p = HarnessUsagePopoverModel(
        workspaceId: current.id, tabId: tab.id, target: stream.usageTarget)
      p.onDismiss = { [weak self, weak p] in
        guard let self, let p, self.model.harnessUsagePopover === p else { return }
        self.dismissPalette()
      }
      stream.usageStore?.refreshIfStale()
      return p
    }
    model.harnessUsagePopover = popover
    presentHarnessPopover(.harnessUsagePopover, stream: stream) { popover.focus() }
  }

  /// モデルポップオーバー表示中の `⌘M`（閉じる）・`⌘R`（候補取得・再取得）を扱う（変換中は欄へ任せ、リピートは消費だけする）。
  func handleOverlayKey(_ event: NSEvent) -> Bool {
    guard model.overlay == .harnessModelPalette,
      let action = HarnessModelPopoverKeyAction.action(for: event),
      IMEComposition.composingTextView(in: window) == nil
    else { return false }
    if !event.isARepeat {
      switch action {
      case .dismiss:
        dismissPalette()
      case .fetchModels:
        MainActor.assumeIsolated { _ = model.harnessModelPalette?.fetchModelsFromKeyboard() }
      }
    }
    return true
  }

  /// 開いているポップオーバーが紐付いた workspace・タブ・面（`.tab`）から離れたら閉じる。
  func dismissHarnessPalettesIfDetached() {
    guard let binding = openHarnessPopoverBinding else { return }
    if case .tab(let active) = presentation,
      active.id == binding.tabId, current.id == binding.workspaceId
    {
      return
    }
    dismissPalette()
  }

  /// ストリーム状態・セッション・問い合わせ変化に合わせて開いているポップオーバーを同期更新する。
  /// 確認待ち中はモデル・承認ポリシー・セッションを自動閉鎖し、Usage と Stash は維持する。
  func syncOpenHarnessPalettes(for tab: WorkspaceTab) {
    guard let binding = openHarnessPopoverBinding, binding.tabId == tab.id else { return }
    let stream = tab.harnessBody?.hostView.streamModel
    let shouldDismissForInquiry = MainActor.assumeIsolated {
      guard let stream, stream.hasActiveInquiry else { return false }
      switch model.overlay {
      case .harnessModelPalette, .harnessApprovalPolicyPalette, .harnessSessionsPalette:
        return true
      default:
        return false
      }
    }
    if shouldDismissForInquiry {
      dismissPalette()
      return
    }
    MainActor.assumeIsolated {
      switch model.overlay {
      case .harnessModelPalette:
        model.harnessModelPalette?.sync()
      case .harnessApprovalPolicyPalette:
        model.harnessApprovalPolicyPalette?.sync()
      case .harnessSessionsPalette:
        guard let stream else { return }
        model.harnessSessionsPalette?.update(snapshot: sessionsSnapshot(of: stream))
      default:
        break
      }
    }
  }

  /// 開いているポップオーバーの種別をトリガーの開状態とアンカー追跡へ反映する（他タブの残留は解除する）。
  func syncHarnessPopoverTracking() {
    let binding = openHarnessPopoverBinding
    MainActor.assumeIsolated {
      for ref in store.allTabs() {
        guard let stream = ref.tab.harnessBody?.hostView.streamModel else { continue }
        if let binding, ref.tab.id == binding.tabId {
          if stream.activePopoverKind != binding.kind { stream.activePopoverKind = binding.kind }
          stream.popoverAnchorHost.startTracking(binding.kind) { [weak self] in
            self?.refreshHarnessPopoverAnchor()
          }
        } else {
          if stream.activePopoverKind != nil { stream.activePopoverKind = nil }
          stream.popoverAnchorHost.stopTracking()
        }
      }
    }
    refreshHarnessPopoverAnchor()
  }

  /// ハーネス画面座標で記録したアンカーを、ホストの位置を足してウィンドウ座標へ移す。
  func refreshHarnessPopoverAnchor() {
    guard let binding = openHarnessPopoverBinding, case .tab(let active) = presentation,
      active.id == binding.tabId, let host = active.harnessBody?.hostView,
      let contentView = window.contentView
    else { return }
    let local: HarnessPopoverAnchorGeometry? = MainActor.assumeIsolated {
      host.streamModel?.popoverAnchorHost.geometry(for: binding.kind)
    }
    guard let local else { return }
    let frame = host.convert(host.bounds, to: contentView)
    let originY = contentView.isFlipped ? frame.minY : contentView.bounds.height - frame.maxY
    let next = local.offsetBy(CGPoint(x: frame.minX, y: originY))
    if model.harnessPopoverAnchor != next { model.harnessPopoverAnchor = next }
  }

  private var openHarnessPopoverBinding: HarnessPopoverBinding? {
    MainActor.assumeIsolated {
      let ids: (UUID, Int)?
      switch model.overlay {
      case .harnessModelPalette:
        ids = model.harnessModelPalette.map { ($0.workspaceId, $0.tabId) }
      case .harnessApprovalPolicyPalette:
        ids = model.harnessApprovalPolicyPalette.map { ($0.workspaceId, $0.tabId) }
      case .harnessSessionsPalette:
        ids = model.harnessSessionsPalette.map { ($0.workspaceId, $0.tabId) }
      case .harnessUsagePopover:
        ids = model.harnessUsagePopover.map { ($0.workspaceId, $0.tabId) }
      case .harnessStashPopover:
        ids = model.harnessStashPopover.map { ($0.workspaceId, $0.tabId) }
      default:
        ids = nil
      }
      guard let ids, let kind = model.overlay.harnessPopoverKind else { return nil }
      return HarnessPopoverBinding(kind: kind, workspaceId: ids.0, tabId: ids.1)
    }
  }

  func harnessPopoverStream(for tab: WorkspaceTab) -> HarnessStreamModel? {
    guard !model.overlay.isModal, case .tab(let active) = presentation, active === tab
    else { return nil }
    return tab.harnessBody?.hostView.streamModel
  }

  func presentHarnessPopover(
    _ overlay: AppShellModel.Overlay,
    stream: HarnessStreamModel,
    focus: @MainActor () -> Void
  ) {
    model.harnessPopoverAnchor = nil
    model.overlay = overlay
    model.harnessPopoverFallbackPlacement = MainActor.assumeIsolated { stream.popoverPlacement }
    syncHarnessPopoverTracking()
    MainActor.assumeIsolated { focus() }
    reconfirmFocusNextTick()
  }

  @MainActor
  private func sessionsSnapshot(of stream: HarnessStreamModel)
    -> HarnessSessionsPaletteModel
    .Snapshot
  {
    HarnessSessionsPaletteModel.Snapshot(
      sessions: stream.sessions, inquiries: stream.inquiries,
      activeSessionId: stream.activeDisplayedSessionId)
  }

  /// 閉じたあとに完了した切替の結果。同じタブのモデルポップオーバーを開き直していればそちらへ渡し、閉じていれば
  /// 失敗だけを一時バナーで示す（会話が終わっている・確定後に中断したときは示さない）。
  private func routeDetachedModelResult(
    _ result: HarnessModelTargetResult,
    tab: WorkspaceTab,
    stream: HarnessStreamModel?,
    generation: UInt64?
  ) {
    MainActor.assumeIsolated {
      if model.overlay == .harnessModelPalette, let front = model.harnessModelPalette,
        front.tabId == tab.id
      {
        front.applyExternalResult(result)
        return
      }
      guard case .rejected(let reason) = result, let stream, stream.isLive,
        stream.interruptGeneration == generation
      else { return }
      stream.presentTransientHandoffError(reason)
    }
  }
}

/// 開いているカード直結ポップオーバーの種別と、紐付いた workspace・タブ。
private struct HarnessPopoverBinding {
  let kind: HarnessPopoverAnchorKind
  let workspaceId: UUID
  let tabId: Int
}
