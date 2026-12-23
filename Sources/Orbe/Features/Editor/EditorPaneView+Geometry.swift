import AppKit
import OrbeEditorCore

/// 骨の幾何——上のバー（全幅）、その下に左の列（開いているとき。狭い面では表示幅を切り詰める）｜本体——を解き、
/// `layout()` で host・本体・境の当たりを置く。
extension EditorPaneView {
  /// 左の列の幅（開いていれば表示幅 ＋ 右の hairline、閉じていれば 0）。
  var sideWidth: CGFloat {
    sidebar.isOpen ? shownSidebarWidth + Theme.Stroke.hairline : 0
  }

  /// 左の列の表示幅。記憶の幅を、本体に最低幅が残るところまで切り詰める（記憶は変えない——面が
  /// 広がれば記憶の幅に戻る）。面がそれでも足りなければ残りをそのまま分け、0 まで縮む。
  var shownSidebarWidth: CGFloat { min(sidebar.width, max(0, sidebarCeiling)) }

  /// 本体に最低幅を残したときの左の列の幅の上限。
  var sidebarCeiling: CGFloat {
    bounds.width - Theme.Stroke.hairline - Theme.Layout.editorBodyMinWidth
  }

  /// 左の列の境の当たりを結ぶ——掴んだときの起点は左の列の表示幅とし、ドラッグで幅を変え、離すと書き戻し、
  /// ダブルクリックで標準の幅に戻す。
  func wireSidebarHandle() {
    sidebarHandle.shownWidth = { [weak self] in self?.shownSidebarWidth ?? 0 }
    sidebarHandle.onDrag = { [weak self] width in self?.resizeSidebar(to: width) }
    sidebarHandle.onRelease = { [weak self] in self?.sidebar.commit() }
    sidebarHandle.onDoubleClick = { [weak self] in self?.sidebar.resetWidth() }
  }

  /// ドラッグ中の幅。面が決めるのは本体に最低幅が残るまでで、幅の範囲は状態が守る。面が狭くて左の列を下限の幅
  /// すら出せないときは掴んでも動かせないので、記憶に触れない。境が動かないドラッグ（切り詰め中に上限へ
  /// 押し付ける）も記憶を書き換えない——記憶は「境を動かした」ときだけ変わる。
  func resizeSidebar(to width: CGFloat) {
    let ceiling = sidebarCeiling
    guard ceiling >= Theme.Layout.editorSidebarMinWidth else { return }
    let target = min(width, ceiling)
    guard target != shownSidebarWidth else { return }
    sidebar.setWidth(target)
    needsLayout = true  // setWidth は立てない（観測は次のターン）。その場で置き直すために明示する。
    layoutSubtreeIfNeeded()
  }

  /// 左の列の幅・開閉と PR のパネルのツリーかリストかを観測して置き直す（左の列はアプリ全体で 1 つなので、全連の面が
  /// 同時に受ける——焦点を持っていた面だけが動く）。
  func observeSidebar() {
    withObservationTracking {
      _ = sidebar.width
      _ = sidebar.isOpen
      _ = sidebar.pullRequestFilesAsTree
    } onChange: { [weak self] in
      // 変わる直前に呼ばれるので、焦点がどのパネルにあったかはここで取る。
      let held = MainActor.assumeIsolated { self?.panelHoldingFocus }
      DispatchQueue.main.async {
        guard let self else { return }
        self.sidebarDidChange(held: held)
        self.observeSidebar()
      }
    }
  }

  /// 左の列の中身を、今の画面と Files の左の列の中身に合わせる（セッションの変化と、Files の左の列の中身の変化で呼ぶ）。
  /// 画面が替われば、面の中の確認をキャンセルで閉じ、ポップアップを閉じる。ソース管理タブと PR タブは毎回セッションと同期する。
  func syncPanel() {
    syncScmTab()
    syncPrTab()
    let next = EditorShellModel.Panel(screen: group?.editor.screen ?? .files, files: filesPanel)
    guard next != shell.panel else { return }
    let held = panelHoldingFocus
    if next.screen != shell.panel.screen {
      confirm.close(.itemGone)
      popup.close(.itemGone)
    }
    shell.panel = next
    sidebarDidChange(held: held)
  }

  /// セッションの `diffMode(on: .changes)` を `scm.tab` へ一方向反映する。
  /// 切替時は 焦点退避 → 両タブの焦点・間引きクリア → タブ反映 の順を厳守する。
  private func syncScmTab() {
    let next: ScmPanel.Tab =
      group?.editor.diffMode(on: .changes) == .commits ? .graph : .changes
    guard next != scm.tab else { return }
    if focusIsInSourceControl { reclaimSidebarFocus() }
    scm.willChangeTab()
    scm.applyTab(next)
  }

  /// セッションの `diffMode(on: .pullRequest)` を `pullRequest.tab` へ一方向反映する。
  /// 切替時は 焦点退避 → 両タブの焦点・間引きクリア → タブ反映 の順を厳守する。
  private func syncPrTab() {
    let next: PrPanel.Tab =
      group?.editor.diffMode(on: .pullRequest) == .commits ? .commits : .files
    guard next != pullRequest.tab else { return }
    if focusIsInPullRequest || pullRequest.isFilterFocused { reclaimSidebarFocus() }
    pullRequest.willChangeTab()
    pullRequest.applyTab(next)
  }

  /// 左の列の開閉・中身・PR のパネルのツリーかリストかが変わった。置き直し、エクスプローラーが隠れれば行内入力は終わり、
  /// 検索パネルの見え隠れで一致の地と今の項目（キーの札 ↵）を写し直し、画面で一覧が行を組むかを決め直し、PR のパネルの
  /// 行を組み直す。この面の
  /// パネルにあった焦点（`held`）は、そのパネルが隠れたら面の行き先へ戻す。左の列を閉じたら、ソース管理パネルと PR の
  /// パネルは隠れたことにする（一覧は画面の間は行を組み続けるが、待っている開き・焦点の要求・欄の変換中の字は捨てる）。
  private func sidebarDidChange(held: EditorShellModel.Panel?) {
    needsLayout = true
    if !sidebar.isOpen || shell.panel != .files { tree.cancelInput() }
    if let held, !sidebar.isOpen || shell.panel != held { reclaimSidebarFocus() }
    if !sidebar.isOpen {
      scm.panelDidHide()
      pullRequest.panelDidHide()
    }
    updatePanelsShown()
    pullRequest.rebuild()
    syncPullRequestOverviewList()
    pushFindGround()
    refreshCurrentItem()
  }

  /// 焦点を持っている左の列のパネル（エクスプローラーの絞り込みの欄か行内入力、検索パネルの入力欄か列、ソース管理パネルの列、
  /// PR のパネルの絞り込みの欄か列）。
  var panelHoldingFocus: EditorShellModel.Panel? {
    switch shell.panel {
    case .files: return tree.explorerFocus != nil ? .files : nil
    case .search: return focusIsInSearchPanel ? .search : nil
    case .sourceControl: return focusIsInSourceControl ? .sourceControl : nil
    case .pullRequest:
      return focusIsInPullRequest || pullRequest.isFilterFocused ? .pullRequest : nil
    }
  }

  /// 本体（文書の並び・差分の面の並び・空の器・PR の案内）の矩形——バーの下、左の列の右。面の幅が左の列の線の幅にも
  /// 満たなければ、面の右端に幅 0 で置く（面の外に置かない）。
  var bodyRect: NSRect {
    let top = Theme.Layout.editorBar
    let left = min(sideWidth, bounds.width)
    return NSRect(
      x: left, y: top, width: bounds.width - left, height: max(0, bounds.height - top))
  }

  /// 置き場の矩形——右端は面の右端から 12、上端はバーの下端から 6、幅は失敗の札の最大幅（面が狭ければ面の幅 − 24）、
  /// 高さはバーより下いっぱいから下の余白を引いた高さ。
  var dockRect: NSRect {
    let trailing = Theme.Layout.editorDockTrailing
    let width = max(0, min(Theme.Layout.editorDockWidth, bounds.width - trailing * 2))
    let top = Theme.Layout.editorBar + Theme.Layout.editorDockTop
    return NSRect(
      x: bounds.width - trailing - width, y: top, width: width,
      height: max(0, bounds.height - top - Theme.Layout.editorDockBottom))
  }

  /// 本体上端の行選択バナーを出しているか。
  var showsSelectionBanner: Bool { diffList?.lineSelection != nil }

  /// 行選択バナーの高さ（出していない間は 0）。
  var selectionBannerHeight: CGFloat {
    showsSelectionBanner ? min(Theme.Layout.editorDiffSelectionBanner, bodyRect.height) : 0
  }

  /// 差分の面の並びの矩形（行選択バナーが出ている間は上端をバナー分だけ押し下げる）。
  var diffStackRect: NSRect {
    let banner = selectionBannerHeight
    return NSRect(
      x: bodyRect.minX, y: bodyRect.minY + banner, width: bodyRect.width,
      height: max(0, bodyRect.height - banner))
  }

  /// 本体の上端の帯（行選択バナー＋差分の並びの上端に留まる見出し）の高さ。
  var bodyBandHeight: CGFloat {
    guard let diffList else { return 0 }
    let banner = selectionBannerHeight
    let header =
      diffList.hasStickyHeaderAtTop
      ? min(Theme.Layout.editorDiffHeader, max(0, bodyRect.height - banner)) : 0
    return banner + header
  }

  /// 骨の view を重ねる——下から、バーの地・バーより下（その地・左の列・空の器・PR の案内・左の列の境の当たり・置き場。本体の
  /// 面と差分の面の並びは境の当たりの下に足す）・上のバー・面の中の確認（面いっぱい。出ている間だけ見せる）。
  func assembleViews() {
    for view in [barGround, belowGround, belowBar] {
      view.wantsLayer = true
      view.autoresizingMask = []
    }
    addSubview(barGround)
    addSubview(belowBar)
    belowBar.addSubview(belowGround)
    for host in [sideHost, faceHost, pullRequestNoticeHost, barHost] as [NSView] {
      // SwiftUI 背景の alpha を窓まで通す（透過時に不透明ラスタで塞がない）。
      host.wantsLayer = true
      host.layer?.isOpaque = false
      host.autoresizingMask = []
      (host === barHost ? self : belowBar).addSubview(host)
    }
    // 左の列と本体の host は、中身を自分の枠の中だけに描く（NSView は既定で枠の外へも描く）——中身の最小の幅が枠より
    // 広くても、隣の区画の上に描かない。
    for host in [sideHost, faceHost, pullRequestNoticeHost] as [NSView] {
      host.clipsToBounds = true
    }
    sidebarHandle.autoresizingMask = []
    sidebarHandle.highlight = ColumnResizeHandle.Highlight(
      color: Theme.Color.accentPrimary, width: Theme.Layout.editorResizeHighlight)
    belowBar.addSubview(sidebarHandle)
    selectionBannerHost.wantsLayer = true
    selectionBannerHost.layer?.isOpaque = false
    selectionBannerHost.autoresizingMask = []
    selectionBannerHost.clipsToBounds = true
    selectionBannerHost.isHidden = true
    belowBar.addSubview(selectionBannerHost, positioned: .below, relativeTo: sidebarHandle)
    dockHost.wantsLayer = true
    dockHost.layer?.isOpaque = false
    dockHost.autoresizingMask = []
    belowBar.addSubview(dockHost)
    confirmHost.autoresizingMask = []
    confirmHost.isHidden = true
    addSubview(confirmHost)
  }

  override func layout() {
    // 見せ方は面の枠を置く前に決める——並列とインラインで区画の中身が変わり、開いた直後に送る位置も見せ方で変わる。見せ方と
    // 文書の見え方を替えることと面の枠を置くことは、面への 1 つの取引にまとめる。
    transactSurfaces {
      fitDiffMode()
      fitDocumentLook()
      placeBodySurfaces()
    }
    super.layout()
    let sideWidth = self.sideWidth
    let bar = Theme.Layout.editorBar
    let below = max(0, bounds.height - bar)
    barHost.frame = NSRect(x: 0, y: 0, width: bounds.width, height: min(bar, bounds.height))
    barGround.frame = barHost.frame
    belowBar.frame = bounds
    belowGround.frame = NSRect(x: 0, y: bar, width: bounds.width, height: below)
    sideHost.frame = NSRect(x: 0, y: bar, width: min(sideWidth, bounds.width), height: below)
    faceHost.frame = bodyRect
    pullRequestNoticeHost.frame = bodyRect
    // 当たりは境を動かせるときだけ（`resizeSidebar` の guard と同じ条件）——動かない面に出すと本体の左端を
    // 覆ってリサイズカーソルだけが出る。当たりの中央は hairline の中央。
    sidebarHandle.isHidden =
      !sidebar.isOpen || sidebarCeiling < Theme.Layout.editorSidebarMinWidth
    sidebarHandle.frame = NSRect(
      x: sideWidth - (Theme.Stroke.hairline + Theme.Layout.editorSidebarHandle) / 2, y: bar,
      width: Theme.Layout.editorSidebarHandle, height: below)
    layoutDock()
    layoutLinkHover()
    layoutItemList()
    confirmHost.frame = bounds
    // 待ちは本体の面の枠を置き終えた後に通す——文書は見えている範囲が、差分は最初の位置と見えている区画が、枠で決まる。
    prepareBodyIfVisible()
  }

  /// エディター面が画面に見えていれば、本体の整形表示に面を貸し、文書・差分を初めて見せる前の上限つきの待ちを通す（2 回目以降は文書・差分が何もしない）。
  /// 隠れた面・窓に無い面では待たず、面が見えたときに待つ——エディターを閉じた連を復元しても main を止めない。呼ぶのは面の
  /// 配置（`layout()`）の最後だけ。配置は描く前に、main の runloop の 1 周の終わりか、利用者の操作の中の
  /// `layoutSubtreeIfNeeded()` で走り、どちらも文書の受け取りの知らせの外になる。受け取りの知らせの中から pane を同期で配置
  /// させない——`EditorDocument.prepareToShow` は受け取りの途中で呼ばれると、待たないときも precondition で止まる（待てば
  /// 同じ文書の受け取りが入れ子になる）。
  func prepareBodyIfVisible() {
    guard isFaceVisible else { return }
    switch body {
    case .document(let shown): shown.document.prepareToShow()
    case .rendered(let shown): prepareRendered(shown)
    case .diff(let list): list.prepareToShow()
    case .pullRequestNotice, .empty: break
    }
  }

  /// 本体の view（文書の並び・整形表示の面・差分の面の並び）を載せる（枠は `placeBodySurfaces` が置く）。左の列の境の当たり（hairline を
  /// 跨ぐ）は本体の左端と重なるので、本体の view はそれより下。
  func installBody(_ view: NSView) {
    view.autoresizingMask = []
    belowBar.addSubview(view, positioned: .below, relativeTo: sidebarHandle)
  }

  /// 本体の面の枠を置く 1 か所——文書の並びも整形表示の面も差分の面の並びも本体の矩形（→ `layoutDiff`）。面を本体に載せる所と配置が、
  /// どちらもここを通る（枠の式が食い違うと、配置のたびに面が折り返し直す）。
  func placeBodySurfaces() {
    if case .document(let shown) = body { shown.view.frame = bodyRect }
    if let rendered, rendered.isShown { rendered.view.frame = bodyRect }
    if let diffList {
      layoutDiff(diffList)
    } else if !selectionBannerHost.isHidden {
      selectionBannerHost.isHidden = true
    }
  }

  /// 今のエディター面の幅で文書に載せる見え方——エディター面の幅が `editorMinimapHiddenWidth` 以下ならミニマップを
  /// 出さない（条件は、左の列の幅に依らないエディター面の幅）。
  var documentLook: SurfaceLook {
    .code(showsMinimap: bounds.width > Theme.Layout.editorMinimapHiddenWidth)
  }

  /// 本体がコード表示なら、そのテキスト面の見え方を今のエディター面の幅に合わせる（配置の最初に呼ぶ）。差分の見せ方と同じく、
  /// エディター面が見えていない間は替えず、見えたときの配置で合わせる。
  func fitDocumentLook() {
    guard isFaceVisible, let document else { return }
    documentLook.apply(to: document.surface)
  }

  /// 本体の面への操作を、1 つの取引にまとめる（→ `EditorSurfaces.transact`）。
  func transactSurfaces(_ body: () -> Void, then: (() -> Void)? = nil) {
    guard let surfaces = group?.editor.surfaces else {
      body()
      then?()
      return
    }
    surfaces.transact(body, then: then)
  }
}
