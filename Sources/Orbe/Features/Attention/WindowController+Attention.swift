import AppKit
import OrbeSound

/// Attention パレットの提示と、Attention snapshot（単一情報源 `AttentionStore`）の流し込み。
/// 加えて、知らせ 1 件（`ChromeNotification`）をメニューバー②・通知センターと通知音へ流す口と、
/// 見ていないタブの状態変化をその 1 件として成立させる入口を持つ。
extension WindowController {
  /// `flushChrome` から呼ぶ snapshot 更新（既存 coalesce に相乗り。新たな走査タイミングは作らない）。
  /// パレット表示中は開いたまま行を追従させる（`reloadPalette` と同じ流儀）。
  func refreshAttentionSnapshot() {
    attentionStore.apply(rows: AttentionSnapshot.rows(of: workspaces, localization: localization))
    if model.overlay == .attentionPalette {
      model.attentionPalette?.setRows(attentionStore.rows)
    }
  }

  /// ⌘⌘（前面時）のトグル。開いていれば閉じ、他パレット表示中は差し替える（既存パレット同士の
  /// 遷移規約）。差し替えてはならない画面（`Overlay.isModal`）の間は no-op。
  /// ヘルプ（⌘H）表示中も no-op——ヘルプはショートカットを試し押しして確かめる場で、押下は
  /// キーボード点灯と行ハイライトにのみ使う（実動作するのは ⌘H と esc だけ）。ヘルプに載る
  /// ⌘⌘ はそこで必ず試されるため、この規律から外すと試し押しでヘルプ自体が消える。
  func toggleAttentionPalette() {
    guard !model.overlay.isModal, model.overlay != .help else { return }
    switch model.overlay {
    case .attentionPalette:
      dismissPalette()
    case .taskPalette:
      // タスク画面は畳まずに差し替わるので、打ちかけの編集をここで確定する。
      settleTaskPaletteEditing()
      showAttentionPalette()
    default:
      showAttentionPalette()
    }
  }

  /// Attention パレットを開く（TopBar ストリップのクリック・⌘⌘）。既に開いていれば再フォーカス。
  func showAttentionPalette() {
    if model.overlay == .attentionPalette {
      model.attentionPalette?.focus()
      return
    }
    let p = AttentionPaletteModel(localization: localization)
    p.onDismiss = { [weak self] in self?.dismissPalette() }
    p.onFocusRow = { [weak self] row in
      guard let self else { return }
      self.focusAttentionRow(row, respectsModalGuard: false)
      self.dismissPalette()  // done のフォーカス消費は select() 経由で既存規律どおり効く
    }
    p.setRows(attentionStore.rows)
    model.attentionPalette = p
    model.overlay = .attentionPalette
    p.focus()
    reconfirmFocusNextTick()  // 別 overlay からの遷移で去りゆくカードの teardown に勝つ
  }

  /// Attention パレット・メニューバー②クリック・ドロップダウン行クリックが共用するタブ移動口。
  /// ハーネス待ち行では対象タブが現在 `waiting` 中のときに限り問い合わせ元セッションへのフォーカス要求を渡す
  /// （行の問い合わせが既に解消済みなら現在の先頭問い合わせへフォールバック）。
  func focusAttentionRow(_ row: AttentionRow, respectsModalGuard: Bool = true) {
    if respectsModalGuard, model.overlay.isModal { return }
    guard case .success = controlFocusTab(tabId: row.tabId) else { return }
    guard let requestedSessionId = row.inquirySessionId,
      let body = controlResolveTab(row.tabId)?.harnessBody
    else { return }
    MainActor.assumeIsolated {
      if body.hasActiveInquiry(sessionId: requestedSessionId) {
        body.requestFocusInquiry(sessionId: requestedSessionId)
      } else if body.projectedStatus?.state == "waiting",
        let latestSessionId = body.projectedStatus?.inquirySessionId
      {
        body.requestFocusInquiry(sessionId: latestSessionId)
      }
    }
  }

  /// 知らせ 1 件を通知音と、メニューバー②か通知センターのどちらかへ流す。成立条件（見ているか・所属）は知らせを組む側が
  /// 1 回だけ解き、面ごとに判断しない。通知センターの形を持つ知らせは、その時点で許可があれば通知センターへ、無い・出せな
  /// ければ②へ出し、許可が未確認なら求める（答えは待たない——待つ間、知らせがどこにも届かないため）。音は答えを待たずに
  /// 鳴らす。②の滞留は知らせが持つ発信元 workspace の実効設定（`menubar-notification-duration`）から決まり、その到来が
  /// 終わるまで動かない——設定を変えても今出ているピルには効かず、次の到来から効く。
  func deliver(_ notification: ChromeNotification) {
    playNotificationSound(notification)
    guard let content = notification.systemNotification else {
      return showMenuBarNotice(notification)
    }
    systemNotifier.isAuthorized { [weak self] authorized in
      guard let self else { return }
      guard authorized else {
        self.systemNotifier.requestAuthorizationIfUndetermined()
        return self.showMenuBarNotice(notification)
      }
      self.systemNotifier.post(content) { [weak self] posted in
        if !posted { self?.showMenuBarNotice(notification) }
      }
    }
  }

  private func showMenuBarNotice(_ notification: ChromeNotification) {
    attentionStore.noteTransient(
      notification.notice,
      dwell: TimeInterval(notification.settings[SettingKeys.menuBarNotificationDuration]))
  }

  /// 知らせ 1 件の文脈。メニューバー②・通知センターと通知音は、この 1 つを投影する面。
  struct ChromeNotification {
    let notice: MenuBarNotice
    /// 発信元（タブ・タスク）が属する workspace の実効設定。workspace 上書き（「この workspace で起きた
    /// 変化の通知はこう」）が意味を持つのはこの読み方だけ——見ている workspace の値ではない。
    /// workspace の無いタスクは全体の設定。
    let settings: EffectiveSettings
    /// 通知センターへ出す形。nil の知らせは通知センターへ出さない。
    var systemNotification: SystemNotificationContent?

    /// 鳴らす音。agent は状態から、タスクの知らせは完了の音、自動化の知らせは出した回なら完了の音・失敗した回なら
    /// 人の操作を待つ音。
    var soundEvent: AgentSoundEvent? {
      switch notice {
      case .agent(let row): AgentSoundEvent(rawValue: row.state)
      case .task: .done
      case .automation(let automation): automation.failed ? .waiting : .done
      }
    }
  }

  /// 状態変化 1 件を通知として成立させる（成立しなければ nil＝どの面も何もしない）。
  ///
  /// 成立しないのは 2 つ。**見ているタブ**——端末にその結果もプロンプトも出ている面で、
  /// 注意を二重に奪わないため。もう 1 つは**未activatedタブ**——対象は一覧と同じ activatedタブの
  /// ライブスロットのみで、一覧にもピルにも出ない通知だけが届くとユーザは出所を辿れない。
  func agentNotification(for tab: WorkspaceTab) -> ChromeNotification? {
    // 抑制するのは「見ているタブが実在し、かつそのタブ」のときだけ。visibleTab が
    // nil＝背面なら誰も見ていないので必ず成立する。
    if let visibleTab, tab === visibleTab { return nil }
    guard tab.activated, let status = tab.agentStatus,
      let ws = workspaces.first(where: { ws in ws.tabs.contains { $0 === tab } })
    else { return nil }
    let row = AttentionRow(
      tabId: tab.id,
      workspaceName: ws.name,
      tabTitle: tab.displayTitle(workspaceRoot: ws.rootPath),
      state: status.state,
      message: status.state == "working" ? nil : status.message?.resolve(with: localization),
      stateChangedAt: status.stateChangedAt,
      inquirySessionId: status.inquirySessionId,
      inquiryCount: status.inquiryCount)
    return ChromeNotification(
      notice: .agent(row), settings: settingsStore.effective(override: ws.settingsOverride))
  }
}
