import AppKit

/// ウィンドウ単一の内蔵ブラウザ層（Z=2）の配線・開閉・モード切替・フォーカス同期。
extension WindowController {
  static func makeBrowserSession(language: Language) -> BrowserSession {
    MainActor.assumeIsolated {
      BrowserSession(store: BrowserStore.open(language: language))
    }
  }

  static func makeBrowserAppleHandoffPublisher() -> BrowserAppleHandoffPublishing {
    MainActor.assumeIsolated {
      BrowserAppleHandoffPublisher.make()
    }
  }

  func startBrowserSession() {
    MainActor.assumeIsolated {
      syncBrowserLiveVisibility()
      browserSession.start(initialWorkspaceId: current.id, workspaceName: current.name)
      syncBrowserLiveTargets()
    }
  }

  func syncBrowserDefaultFreeSpaceNames() {
    MainActor.assumeIsolated {
      _ = browserSession.store.syncDefaultFreeSpaceNames(to: localization.language)
    }
  }

  func stopBrowserSession(flushingActiveTab: Bool = false) {
    MainActor.assumeIsolated {
      browserAppleHandoffPublisher.invalidate()
      browserSession.stop(flushingActiveTab: flushingActiveTab)
    }
  }

  /// `BrowserLayerView` と `OrbeWindow` のフォーカス監視・Apple Handoff 同期を配線する。
  func wireBrowser() {
    window.onFirstResponderChange = { [weak self] responder in
      self?.firstResponderDidChange(responder)
    }
    window.keyViewContainmentBoundary = { [weak self] in
      guard let self, self.model.overlay == .none else { return nil }
      return self.browserView.keyViewContainmentBoundary
    }
    window.keyViewBlockedSubtree = { [weak self] in
      guard let self, self.model.overlay != .none else { return nil }
      return self.model.stage
    }
    browserView.isHostOverlayPresented = { [weak self] in
      guard let self else { return false }
      return self.model.overlay != .none
    }
    MainActor.assumeIsolated {
      browserSession.canAutoOpenExternalURL = { [weak self] trigger in
        guard let self,
          self.window.isKeyWindow, self.model.overlay == .none, !self.browserPeeking
        else { return false }
        switch trigger {
        case .explicitLoad:
          return true
        case .pageNavigation:
          return self.browserView.focusIsInside && self.browserView.interactionContext == .page
        }
      }
    }
    browserView.onWindowCommand = { [weak self] command in
      guard let self, self.model.overlay == .none else { return }
      self.handleWindowCommand(command)
    }
    browserView.onRequestModeChange = { [weak self] mode, animated in
      self?.setBrowserMode(mode, animated: animated)
    }
    browserView.onAppleHandoffContextChange = { [weak self] in
      self?.syncBrowserAppleHandoffActivity()
    }
    wireBrowserLive()
  }

  /// 端末リンククリック由来の HTTP(S) URL を共通ルータで振り分け、内蔵ブラウザまたは既定外部ブラウザで開く。
  func openTerminalWebURL(_ url: URL, forceExternal: Bool = false) {
    MainActor.assumeIsolated {
      guard
        let decision = BrowserURLRouter.route(
          url: url,
          source: .terminal(forceExternal: forceExternal),
          externalHosts: browserSession.store.externalHandoffHosts,
          bypassedHosts: [])
      else { return }
      switch decision {
      case .externalDirect(let targetURL, _), .externalWithCard(let targetURL, _):
        _ = browserSession.services.openExternalURL(targetURL)
      case .inApp(let targetURL):
        if browserMode == .closed {
          guard browserSession.prepareTerminalURLTab(targetURL) != nil else { return }
          setBrowserMode(.sheet, animated: true)
        } else {
          browserView.prepareForIncomingNavigation()
          guard browserSession.openTerminalURLWhileOpen(targetURL) != nil else { return }
          browserWasFocused = true
          if model.overlay == .none {
            browserView.focusBrowser()
          }
          syncBrowserFocusVisual()
        }
      }
    }
  }

  /// `⌘B`。フォーカス位置を問わず純粋トグルで開閉する（閉 → 右シート、右シート・全面 → 閉）。
  func toggleBrowser() {
    setBrowserMode(browserMode.isOpen ? .closed : .sheet, animated: true)
  }

  /// Z=2 ブラウザ層のモード変更の単一入口（単独操作用）。
  /// `optionHold` を打ち切ってから `syncPeekState` で Z=1/Z=2 の透かしと露出端末の `done` 消費を同期する。
  func setBrowserMode(_ next: BrowserMode, animated: Bool, focusingBrowser: Bool = true) {
    guard next != browserMode else { return }
    let previous = browserMode
    let hadBrowserFocus = previous == .full || browserView.focusIsInside || browserWasFocused
    if previous.isOpen && next == .closed {
      MainActor.assumeIsolated {
        browserSession.recordManualCloseIfViewingRunningLive()
      }
    }
    applyBrowserMode(next, animated: animated)
    syncPeekState(animated: animated)
    syncHarnessPopoversToBrowserMode()
    if next.isOpen {
      if focusingBrowser {
        browserWasFocused = true
        if model.overlay == .none {
          browserView.focusBrowser()
        }
      } else {
        browserWasFocused = false
      }
    } else if previous.isOpen {
      browserWasFocused = false
      if model.overlay == .none {
        let focusIsInUnderlay =
          (window.firstResponder as? NSView)?.isDescendant(of: model.content) == true
        if hadBrowserFocus || !focusIsInUnderlay {
          focusSelection()
        }
      }
    }
    syncBrowserFocusVisual()
  }

  /// 下層へ明示的に移る命令（`select`・`toggleEditorFace`）の共通前処理。
  /// 焦点記憶を必ず下層へ譲り、全面ブラウザは閉じる。`closingSheet` が真なら右シートも閉じ、
  /// 偽なら右シートは URL 編集だけを外因終了して残す。
  /// 途中状態の誤消費を防ぐため `done` 消費と焦点復帰・非焦点見た目の更新は行わず、後続の `renderSelection` に委ねる。
  func yieldBrowserToUnderlay(animated: Bool, closingSheet: Bool = false) {
    browserWasFocused = false
    if browserMode == .full || (closingSheet && browserMode == .sheet) {
      applyBrowserMode(.closed, animated: animated)
    } else if browserMode == .sheet {
      browserView.endURLEditingExternally()
    }
  }

  /// 全面ブラウザはハーネスのポップオーバーを閉じ、右シートは 1 tick 後（配置の確定後）にアンカーを測り直す。
  private func syncHarnessPopoversToBrowserMode() {
    if browserMode == .full {
      dismissHarnessPalettesIfDetached()
    } else {
      DispatchQueue.main.async { [weak self] in self?.refreshHarnessPopoverAnchor() }
    }
  }

  private func applyBrowserMode(_ next: BrowserMode, animated: Bool) {
    browserMode = next
    optionHold.interrupt()
    browserView.setMode(next, animated: animated)
    syncBrowserAppleHandoffActivity()
  }

  /// 前面ウィンドウ・オーバーレイ・めくり・ブラウザ開閉・確定済みページ状態から Apple Handoff の公開を同期する。
  func syncBrowserAppleHandoffActivity() {
    MainActor.assumeIsolated {
      guard browserSession.isStarted else {
        browserAppleHandoffPublisher.invalidate()
        return
      }
      let payload = BrowserAppleHandoffActivityPolicy.resolve(
        isWindowKey: window.isKeyWindow,
        hasOverlay: model.overlay != .none,
        isBrowserOpen: browserMode.isOpen,
        isBrowserPeeking: browserPeeking,
        pageContext: browserView.appleHandoffPageContext)
      browserAppleHandoffPublisher.update(payload)
    }
  }

  /// `OrbeWindow.makeFirstResponder` 成功後の同期通知。
  /// ここでは `makeFirstResponder` を絶対に呼ばない（再帰・フォーカス競合の防止）。
  func firstResponderDidChange(_ responder: NSResponder?) {
    if model.overlay == .none {
      if browserView.focusIsInside {
        browserWasFocused = true
      } else if let view = responder as? NSView, view.isDescendant(of: model.content) {
        browserWasFocused = false
      }
    }
    syncBrowserFocusVisual()
    syncActiveHarnessFocus(firstResponder: responder)
  }

  /// 窓がキーになったときのブラウザ層同期（フォーカス復帰・見た目・Apple Handoff・LIVE 監視間隔）。
  func browserWindowDidBecomeKey() {
    browserView.windowDidBecomeKey()
    syncBrowserFocusVisual()
    syncBrowserAppleHandoffActivity()
    syncBrowserLiveVisibility()
  }

  /// 窓がキーを失ったときのブラウザ層同期（ドラッグ中断・ホバー解除・待機 JS ダイアログ取消・非焦点化・Apple Handoff 取り下げ・LIVE 監視間隔）。
  func browserWindowDidResignKey() {
    browserView.windowDidResignKey()
    syncBrowserAppleHandoffActivity()
    syncBrowserLiveVisibility()
  }

  /// 窓の key 状態・前面オーバーレイ非表示・実 first responder からブラウザ層の見た目（影・左層ベール・ツールバー減光）を同期する。
  func syncBrowserFocusVisual() {
    browserView.setFocused(
      window.isKeyWindow && model.overlay == .none && browserView.focusIsInside)
  }
}
