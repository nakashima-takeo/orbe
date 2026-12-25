import AppKit

/// Home の固定のタブ（`SessionStore.Home`）の生成・交代と、Home の画面の表示・非表示の反映。
extension WindowController {
  /// 固定のタブを作る。CLI の診断は初めて見せるときに行い、起動を待たせない。
  func makeHomeTab(in workspace: Workspace, group: TabGroup) -> WorkspaceTab {
    let tab = wire(
      WorkspaceTab(
        harnessConversationId: UUID(), cwd: HomeFolder.url.path, group: group,
        translucency: chromeTranslucency, binding: .dormant,
        rebind: { [weak self, weak workspace] body in
          guard let self, !isTerminatingHarness else { return }
          bindEmptyConversation(body: body, tab: nil, workspace: workspace)
        }))
    MainActor.assumeIsolated {
      tab.harnessBody?.hostView.streamModel?.home = HomeScreenModel(tips: homeTips)
    }
    return tab
  }

  /// 固定のタブの会話が始まった。そのタブをタブ行の並びへ移し、新しい固定のタブを置く。連は替わらないので、見せている
  /// ビューは付け替わらない。Stash は、送った項目を除いて新しい固定のタブが引き継ぐ。Home の画面から送ったなら、動きを
  /// 付けて会話の画面へ移す。
  @MainActor
  func advanceHomeTab() {
    guard let home = store.home, let index = store.homeIndex, let body = home.tab.harnessBody,
      let stream = body.hostView.streamModel
    else { return }
    let animated =
      stream === shownHomeStream && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let next = makeHomeTab(in: workspaces[index], group: home.tab.group)
    // 開いている一覧は送った会話に付いているので、書いている文を保存して閉じてから移す。
    if model.harnessStashPopover?.tabId == home.tab.id { dismissPalette() }
    if let stash = next.harnessBody?.stash {
      body.stash.move(to: stash, except: body.pendingFirstInput?.stashSeq)
    }
    store.replaceHomeTab(with: next)
    let tabId = home.tab.id
    if animated { statusModel.arrival = StatusRowModel.Arrival(tabId: tabId) }
    stream.leaveHome(animated: animated) { [weak self] in
      if self?.statusModel.arrival?.tabId == tabId { self?.statusModel.arrival = nil }
    }
    refreshChrome()
    scheduleSave()
  }

  /// Home の画面（会話の画面へ移る途中を含む）が見えたか隠れたかを、見せているものから導いて伝える。隠れたら、移る途中の
  /// 動きは打ち切る。固定のタブは開いたままなので、再び見えるたびにドラフトを取り直す。
  func syncHomeScreen() {
    MainActor.assumeIsolated {
      var shown: HarnessStreamModel?
      if case .tab(let tab) = presentation, let stream = tab.harnessBody?.hostView.streamModel,
        stream.home != nil
      {
        shown = stream
      }
      guard shown !== shownHomeStream else { return }
      shownHomeStream?.home?.hide()
      shownHomeStream?.finishLeavingHome()
      shownHomeStream = shown
      guard let home = shown?.home else { return }
      let wasShown = home.hasBeenShown
      home.show(changesTip: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
      // 初めて見えたときは、空の会話の結合が同じ診断を済ませている。
      if wasShown { scheduleHomeDraftRefresh() }
    }
  }

  /// 窓が前面へ戻った。固定のタブが見えたままなら、ドラフトを取り直す。
  func refreshShownHomeDraft() {
    MainActor.assumeIsolated {
      if shownHomeStream?.home?.isPresented == true { scheduleHomeDraftRefresh() }
    }
  }

  /// 描画を待たせないよう、次の tick で取り直す。取り直さないと、離れている間に Orbe の外で CLI を入れたり、ほかのタブで
  /// モデルを選び直したりしていた場合に、古いままになる。
  @MainActor
  private func scheduleHomeDraftRefresh() {
    DispatchQueue.main.async { [weak self] in self?.refreshHomeDraft() }
  }

  /// 固定のタブのドラフトを、導入の診断の今の結果にそろえる。書きかけの文も失敗の知らせも無ければ、新しく開いたのと同じに、
  /// CLI とモデルを初期選択へ戻す。
  @MainActor
  private func refreshHomeDraft() {
    guard !isTerminatingHarness, let index = store.homeIndex,
      let body = store.home?.tab.harnessBody, body.draftConfig != nil,
      let composer = body.hostView.streamModel?.composer
    else { return }
    let inspection = inspectHarnessWorkspace(workspaces[index])
    let selectsAnew =
      body.connectFailure == nil && composer.draft.isEmpty && !composer.isComposing
    let availabilityChanged = inspection.environment != body.draftEnvironment
    body.updateDraftEnvironment(inspection.environment) { draft, failure in
      if selectsAnew { draft.adoptSelection(of: inspection.makeInitialDraft()) }
      return inspection.refreshFreshDraft(
        &draft, failure: failure, availabilityChanged: availabilityChanged)
    }
  }
}
