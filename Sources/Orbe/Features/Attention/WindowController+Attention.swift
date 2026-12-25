import AppKit
import OrbeSound

/// Attention パレットの提示と、Attention snapshot（単一情報源 `AttentionStore`）の流し込み。
/// 加えて、知らせ 1 件（`ChromeNotification`）をメニューバー②と通知音へ流す口と、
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
    if model.overlay == .attentionPalette {
      dismissPalette()
    } else {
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
    p.onFocusRow = { [weak self] row in self?.focusAttentionRow(row) }
    p.setRows(attentionStore.rows)
    model.attentionPalette = p
    model.overlay = .attentionPalette
    p.focus()
    reconfirmFocusNextTick()  // 別 overlay からの遷移で去りゆくカードの teardown に勝つ
  }

  /// Attention パレット・メニューバー②クリック・ドロップダウン行クリックが共用するタブ移動口。人が「このタブへ」と指した
  /// 操作なので、移った後に前面の overlay を閉じ、そのタブへフォーカスを着ける。外から閉じてはならない画面が前面に
  /// ある間（`AppShellModel.overlayMustStayOpen`）は何もしない。
  /// ハーネス待ち行では対象タブが現在 `waiting` 中のときに限り問い合わせ元セッションへのフォーカス要求を渡す
  /// （行の問い合わせが既に解消済みなら現在の先頭問い合わせへフォールバック）。
  func focusAttentionRow(_ row: AttentionRow) {
    guard !model.overlayMustStayOpen, case .success = controlFocusTab(tabId: row.tabId)
    else { return }
    if model.overlay != .none { dismissPalette() }
    guard let requestedSessionId = row.inquirySessionId,
      let body = controlResolveTab(row.tabId)?.harnessBody
    else { return }
    MainActor.assumeIsolated {
      body.requestFocusInquiry(preferredSessionId: requestedSessionId)
    }
  }

  /// 知らせ 1 件を通知音とメニューバー②へ流す。成立条件（見ているか・所属）は知らせを組む側が 1 回だけ判定し、面ごとに
  /// 判断しない。②の滞留は知らせが持つ発信元 workspace の実効設定（`menubar-notification-duration`）から決まり、その
  /// 到来が終わるまで動かない——設定を変えても今出ているピルには効かず、次の到来から効く。
  func deliver(_ notification: ChromeNotification) {
    playNotificationSound(notification)
    showTransient(notification)
  }

  /// 知らせ 1 件を、音を鳴らさずにメニューバー②へ流す。
  func showTransient(_ notification: ChromeNotification) {
    attentionStore.noteTransient(
      notification.content,
      dwell: TimeInterval(notification.settings[SettingKeys.menuBarNotificationDuration]))
  }

  /// 知らせ 1 件の文脈。メニューバー②と通知音は、この 1 つを投影する面。
  struct ChromeNotification {
    let content: AttentionStore.TransientContent
    /// 発信元のタブかジョブが属する workspace の実効設定。workspace 上書き（「この workspace で起きた
    /// 変化の通知はこう」）が意味を持つのはこの読み方だけ——見ている workspace の値ではない。
    let settings: EffectiveSettings

    /// 鳴らす音。
    var soundEvent: AgentSoundEvent? {
      switch content {
      case .tab(let row): AgentSoundEvent(rawValue: row.state)
      case .job(let notice, _, _): notice.wait == nil ? .done : .waiting
      }
    }
  }

  /// 状態変化 1 件を通知として成立させる（成立しなければ nil＝どの面も何もしない）。
  ///
  /// 成立しないのは 3 つ。**見ているタブ**——端末にその結果もプロンプトも出ている面で、
  /// 注意を二重に奪わないため。**未activatedタブ**——対象は一覧と同じ activatedタブの
  /// ライブスロットのみで、一覧にもピルにも出ない通知だけが届くとユーザは出所を辿れない。
  /// **ジョブが動かしている会話のタブ**——ジョブが知らせる。
  func agentNotification(for tab: WorkspaceTab) -> ChromeNotification? {
    // 抑制するのは「見ているタブが実在し、かつ `tab` がそれ」のときだけ。窓が key でない間は、手前に見えていても打鍵の
    // 行き先が別にあるため、どのタブも見ているタブに数えず（visibleTab が nil）、通知は必ず成立する。
    if let visibleTab, tab === visibleTab { return nil }
    guard tab.activated, let status = tab.attentionStatus,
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
      content: .tab(row), settings: settingsStore.effective(override: ws.settingsOverride))
  }
}
