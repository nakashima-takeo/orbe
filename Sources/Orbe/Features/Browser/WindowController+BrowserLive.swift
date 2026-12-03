import AppKit

/// 内蔵ブラウザの Worktree localhost `LIVE` 自動検知に関する `WindowController` 配線。
/// workspace ごとの照合ルート集合（`ws.rootPath` 正準化キャッシュ付き）・ウィンドウ可視性連動・初回非奪焦点自動オープンを担う。
extension WindowController {
  func wireBrowserLive() {
    MainActor.assumeIsolated {
      browserSession.onRequestLiveAutoOpen = { [weak self] candidate in
        self?.handleBrowserLiveAutoOpenRequest(candidate)
      }
    }
  }

  func syncBrowserLiveTargets() {
    MainActor.assumeIsolated {
      guard browserSession.isStarted else { return }
      let validWorkspaceIds = Set(workspaces.map(\.id))
      browserLiveRootCache = browserLiveRootCache.filter { validWorkspaceIds.contains($0.key) }
      let homeDirectory = FileManager.default.homeDirectoryForCurrentUser.path
      let targets = workspaces.map { workspace in
        var roots = Set(
          workspace.groups.map(\.key).filter {
            BrowserLivePortFilter.isEligibleWorktreeRoot($0, homeDirectory: homeDirectory)
          })
        let canonicalRoot = canonicalBrowserLiveRoot(for: workspace)
        if BrowserLivePortFilter.isEligibleWorktreeRoot(
          canonicalRoot, homeDirectory: homeDirectory)
        {
          roots.insert(canonicalRoot)
        }
        return BrowserLiveWorkspaceTarget(workspaceId: workspace.id, roots: roots)
      }
      browserSession.updateLiveWorkspaceTargets(targets)
    }
  }

  func resolvedBrowserLiveVisibility() -> BrowserLiveVisibility {
    if window.isKeyWindow {
      return .foreground
    }
    if window.isMiniaturized || !window.occlusionState.contains(.visible) {
      return .hidden
    }
    return .backgroundVisible
  }

  func syncBrowserLiveVisibility() {
    MainActor.assumeIsolated {
      browserSession.updateLiveVisibility(resolvedBrowserLiveVisibility())
    }
  }

  /// 自動オープン 5 条件をすべて満たすときだけ左層のキーボード焦点を保ったまま右シートを開く。
  func handleBrowserLiveAutoOpenRequest(_ candidate: BrowserLiveEntry) {
    MainActor.assumeIsolated {
      guard browserMode == .closed,
        candidate.workspaceId == current.id,
        activeEffectiveSettings()[SettingKeys.browserLiveAutoOpen],
        window.isKeyWindow,
        model.overlay == .none,
        !optionHold.isHolding,
        let handoffHost = candidate.handoffHost,
        !browserSession.store.isExternalHandoffHost(handoffHost),
        browserSession.prepareLiveAutoOpen(candidate) != nil
      else { return }
      setBrowserMode(.sheet, animated: true, focusingBrowser: false)
    }
  }

  func windowDidChangeOcclusionState(_ notification: Notification) {
    syncBrowserLiveVisibility()
  }

  func windowDidMiniaturize(_ notification: Notification) {
    syncBrowserLiveVisibility()
  }

  func windowDidDeminiaturize(_ notification: Notification) {
    syncBrowserLiveVisibility()
  }

  private func canonicalBrowserLiveRoot(for workspace: Workspace) -> String {
    let raw = workspace.rootPath
    if let cached = browserLiveRootCache[workspace.id], cached.raw == raw {
      return cached.canonical
    }
    let canonical = raw.isEmpty ? "" : GitWorktreeRoot.root(of: raw)
    browserLiveRootCache[workspace.id] = (raw: raw, canonical: canonical)
    return canonical
  }
}
