import AppKit
import GhosttyKit
import OrbeEditorCore

final class AppDelegate: NSObject, NSApplicationDelegate {
  enum TerminationState: Equatable {
    case idle
    case confirming
    case shuttingDown
    case readyToTerminate
  }

  private var windowController: WindowController!
  private var menuBarController: MenuBarController?
  private var jobRunner: JobRunner?
  // ⌘⌘ 検知の 2 面。local は前面時（権限不要・常時）、global は背面時（権限あるときだけ install）。
  private var localCmdTap: CmdDoubleTapMonitor?
  private var globalCmdTap: CmdDoubleTapMonitor?
  private(set) var terminationState: TerminationState = .idle

  var confirmUnsaved: ([EditorDocument], Language) -> Bool = { unsaved, language in
    MainActor.assumeIsolated {
      let response = UnsavedGate.alert(count: unsaved.count, language: language).runAppModal()
      return UnsavedGate.proceed(response, discarding: unsaved)
    }
  }

  var confirmUnsavedStash: (Int, Language) -> Bool = { count, language in
    MainActor.assumeIsolated {
      HarnessCloseGate.shouldProceed(
        HarnessCloseGate.stashAlert(count: count, language: language).runAppModal())
    }
  }

  var confirmBusy: ([HarnessCloseGate.BusyKind], Language) -> Bool = { kinds, language in
    MainActor.assumeIsolated {
      HarnessCloseGate.shouldProceed(
        HarnessCloseGate.quitAlert(kinds, language: language).runAppModal())
    }
  }

  /// ハーネスとジョブが止まるのを待つ時間の上限。過ぎたら、止まりきっていなくても終了する。
  var shutdownLimit: TimeInterval = 10

  var hasTerminalProcessForQuit: () -> Bool = {
    ghostty_app_needs_confirm_quit(Ghostty.shared.app)
  }

  var replyToShouldTerminate: (Bool) -> Void = { shouldTerminate in
    NSApp.reply(toApplicationShouldTerminate: shouldTerminate)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    windowController = WindowController()
    MainActor.assumeIsolated { startJobRunner() }
    // 言語変更（初回言語選択の確定・設定パレットの言語行）でメニューを現在言語へ組み直す。
    windowController.onLanguageChanged = { [weak self] in self?.installMainMenu() }
    // 標準 Edit メニューを据える。無いと ⌘V/⌘C/⌘X/⌘A がオーバーレイの入力欄へ届かない（MainMenu 参照）。
    installMainMenu()
    windowController.window.bringToFront()
    ControlServer.shared.start(target: windowController)  // 外部 → Orbe 制御チャネル
    // メニューバー投影（Attention の件数・状態変化とジョブの知らせの一過性表示・ドロップダウン）。
    menuBarController = MenuBarController(
      store: windowController.attentionStore, windowController: windowController,
      localization: windowController.localization)
    // 前面時の ⌘⌘ → Attention パレットのトグル（local monitor は自アプリのイベントのみ・権限不要）。
    localCmdTap = CmdDoubleTapMonitor(scope: .local) { [weak self] in
      guard let self else { return }
      // ドロップダウンは `.nonactivatingPanel` が key を取るので、開いている間の ⌘⌘ は
      // 「他アプリのイベント」ではなくなり global ではなく **local** へ届く。ここで宛先を
      // 分けないと、背面のメイン窓で Attention パレットが無言で開く（開いた覚えのない
      // パレットが次の前面化で出る）。開けたものと同じジェスチャで閉じ切る。
      if let menuBar = self.menuBarController, menuBar.isDropdownOpen {
        menuBar.closeDropdown()
        return
      }
      self.windowController.toggleAttentionPalette()
    }
    syncGlobalCmdTapMonitor()
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
    windowController.pruneUnusedHarnessAdaptersOnLaunch()
  }

  @MainActor
  private func startJobRunner() {
    let runner = JobRunner(
      extensionCatalog: { [weak windowController] in
        windowController?.harnessRuntimeCatalog(workspaceId: $0)
      },
      workspaceFolder: { [weak windowController] id in
        windowController?.workspaces.first { $0.id == id }?.rootPath
      },
      windowUsage: { [weak windowController] in
        windowController?.windowUsage() ?? WorktreeUsage()
      }, harness: JobConversations(windowController.harnessRuntime))
    jobRunner = runner
    ControlServer.shared.jobs = runner
    windowController.connectJobs(runner)
  }

  /// 権限（Accessibility / Input Monitoring）の付与・剥奪を activation 契機で再評価し、
  /// 背面 ⌘⌘ の global monitor を install/remove する（再起動不要。ただし TCC は付与後も
  /// プロセス再起動まで効かないことがある——誘導文言に再起動の注記がある）。
  func applicationDidBecomeActive(_ notification: Notification) {
    syncGlobalCmdTapMonitor()
    remindOfJobs(isFrontmost: true)
  }

  @objc private func didWake() { remindOfJobs(isFrontmost: false) }

  /// ピルのクリックで前面になったときに、クリックで開いた会話を知らせ直さないように、
  /// クリックの処理が済んでから調べる。
  private func remindOfJobs(isFrontmost: Bool) {
    DispatchQueue.main.async { [weak self] in
      self?.windowController?.remindOfJobs(isFrontmost: isFrontmost)
    }
  }

  func applicationDidResignActive(_ notification: Notification) {
    windowController?.keepAppModalAbovePinnedWindow()
  }

  private func syncGlobalCmdTapMonitor() {
    let granted = CmdDoubleTapMonitor.globalMonitoringPermitted
    if granted, globalCmdTap == nil {
      // 背面時の ⌘⌘ → メニューバードロップダウン（global monitor は他アプリのイベントのみ）。
      globalCmdTap = CmdDoubleTapMonitor(scope: .global) { [weak self] in
        self?.menuBarController?.showDropdown()
      }
    } else if !granted {
      globalCmdTap = nil  // 剥奪を検知したら判定ごと止める（flagsChanged だけの誤爆判定はしない）
    }
  }

  /// メインメニューを現在の UI 言語で組み直す（起動時・言語変更時の集約点）。theme が `NSApp.appearance` を
  /// 同期するのと同じ位置づけ。言語未確定（初回）は起動時の描画言語（OS 追従）で建てる。
  func installMainMenu() {
    let language = windowController?.localization.language ?? .systemDefault
    // 表示名は Info.plist（＝ビルド時のチャネルが導出した値）から取る。ここを固定にすると
    // Orbe Dev のメニューだけ「Orbeを終了」と名乗り、共存時の見分けが最も目に付く場所で崩れる。
    let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Orbe"
    let main = MainMenu.build(appName: appName, language: language)
    NSApp.mainMenu = main
    NSApp.servicesMenu = MainMenu.servicesMenu(of: main)
  }

  /// App メニュー「更新を確認…」（target=nil の responder chain 配送でここへ届く）。
  /// 設定パレットの「今すぐ確認」と同一導線——結果は設定›アップデートの状態カードに現れる。
  @objc func checkForUpdates(_ sender: Any?) {
    windowController?.showUpdateCheck()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    handleShouldTerminate(windowController: windowController, jobRunner: jobRunner)
  }

  func handleShouldTerminate(
    windowController target: WindowController?, jobRunner: JobRunner?
  ) -> NSApplication.TerminateReply {
    switch terminationState {
    case .readyToTerminate:
      return .terminateNow
    case .confirming:
      return .terminateCancel
    case .shuttingDown:
      return .terminateLater
    case .idle:
      terminationState = .confirming
      guard confirmQuitIfNeeded(windowController: target, jobRunner: jobRunner) else {
        terminationState = .idle
        return .terminateCancel
      }
      ControlServer.shared.stop()
      target?.beginTerminationGuard()
      let stops = beginShutdown(windowController: target, jobRunner: jobRunner)
      guard !stops.isEmpty else {
        terminationState = .readyToTerminate
        return .terminateNow
      }
      terminationState = .shuttingDown
      // `asyncAfter` は、待つ長さの約 1 割まで遅れることが許されていて、上限を超えうる。
      let limitTimer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
      limitTimer.schedule(deadline: .now() + shutdownLimit, leeway: .nanoseconds(0))
      limitTimer.setEventHandler { [weak self] in
        MainActor.assumeIsolated { self?.completeDeferredTermination() }
      }
      limitTimer.resume()
      Task { @MainActor [weak self] in
        for stop in stops { await stop.value }
        limitTimer.cancel()
        self?.completeDeferredTermination()
      }
      return .terminateLater
    }
  }

  /// ハーネスとジョブを同時に止め始め、止まるのを待つものを返す。
  private func beginShutdown(
    windowController target: WindowController?, jobRunner: JobRunner?
  ) -> [Task<Void, Never>] {
    let jobs = MainActor.assumeIsolated { jobRunner?.beginShutdown() }
    let harnesses = target.flatMap {
      $0.needsDeferredHarnessShutdown ? $0.beginShutdownAllHarnesses() : nil
    }
    return [jobs, harnesses].compactMap { $0 }
  }

  @MainActor
  private func completeDeferredTermination() {
    guard terminationState == .shuttingDown else { return }
    terminationState = .readyToTerminate
    replyToShouldTerminate(true)
  }

  /// 未保存の文書→未保存の Stash→端末プロセス・ハーネス会話・ジョブ（統合 1 回）の順で終了確認する。
  private func confirmQuitIfNeeded(
    windowController target: WindowController?, jobRunner: JobRunner?
  ) -> Bool {
    let language = target?.localization.language ?? .systemDefault
    if let unsaved = target?.unsavedDocuments(), !unsaved.isEmpty {
      guard confirmUnsaved(unsaved, language) else { return false }
    }
    target?.settleHarnessStashEditing()
    let unsavedStashCount = MainActor.assumeIsolated {
      target?.harnessConversationStore.unsavedStashCount ?? 0
    }
    if unsavedStashCount > 0 {
      guard confirmUnsavedStash(unsavedStashCount, language) else { return false }
    }
    let busyKinds = HarnessCloseGate.busyKinds(
      hasTerminal: hasTerminalProcessForQuit(),
      harnessCount: target?.activeOrWaitingHarnessConversationCount() ?? 0,
      jobCount: MainActor.assumeIsolated { jobRunner?.runsToConfirm(in: nil) } ?? 0)
    return busyKinds.isEmpty || confirmBusy(busyKinds, language)
  }

  // 終了時に残存ハーネス子プロセス・DB ロック・デバウンス待ちの構成変更を取りこぼさず確定させる。
  func applicationWillTerminate(_ notification: Notification) {
    ControlServer.shared.stop()
    windowController?.settleSettingsPaletteEditing()
    MainActor.assumeIsolated { windowController?.finalizeHarnessForTermination() }
    windowController?.flushSave()
    MainActor.assumeIsolated { jobRunner?.close() }
  }
}
