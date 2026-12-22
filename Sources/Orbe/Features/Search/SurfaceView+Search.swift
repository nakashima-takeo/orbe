import AppKit

/// スクロールバック検索。検索本体は libghostty 側にあり、本 extension は
/// SearchBar の表示と search 系 binding action への橋渡し・件数表示の更新を担う。
extension SurfaceView {
  /// 検索バーを表示（既出なら再フォーカス）。入力・次/前・終了を surface の
  /// search 系 binding action へ橋渡しする（検索本体は libghostty 側）。
  func showSearch() {
    clearHoveredLink()
    if let bar = searchBar {
      bar.focusField()
      return
    }
    let bar = SearchBar(
      translucency: chromeTranslucency ?? ChromeTranslucency(),
      localization: localization ?? LocalizationStore(language: .systemDefault))
    bar.onNeedleChange = { [weak self] needle in self?.surfaceBinding("search:\(needle)") }
    bar.onNext = { [weak self] in self?.surfaceBinding("navigate_search:next") }
    bar.onPrev = { [weak self] in self?.surfaceBinding("navigate_search:previous") }
    bar.onClose = { [weak self] in self?.closeSearch() }
    addSubview(bar)
    NSLayoutConstraint.activate([
      bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SearchBar.trailingInset),
      bar.topAnchor.constraint(equalTo: topAnchor, constant: Theme.Space.bar),
    ])
    searchBar = bar
    updateLinkHoverTopTrailingReserved()
    bar.focusField()
  }

  private func closeSearch() {
    surfaceBinding("end_search")
    searchBar?.removeFromSuperview()
    searchBar = nil
    searchSelected = nil
    searchTotal = nil
    updateLinkHoverTopTrailingReserved()
    window?.makeFirstResponder(self)
  }

  /// libghostty の SEARCH_TOTAL / SEARCH_SELECTED 通知を受けて件数表示を更新する。検索語を変えても通知が来ないことがある
  /// （大文字小文字だけの違いの場合）ので、検索中の件数は通知だけで書き換える。
  func updateSearchTotal(_ total: Int?) {
    // 一致があるところへ届いた 0 は、前の検索を止めた合図か、一致が消えた通知かを、この時点では見分けられないので、未確定と
    // 読む。新しい検索語の総数はその後に必ず届くので、本当に 0 件なら「一致なし」になる。
    let hadMatches = (searchTotal ?? 0) > 0
    searchTotal = total == 0 && hadMatches ? nil : total
    searchBar?.updateCount(selected: searchSelected, total: searchTotal)
  }
  func updateSearchSelected(_ selected: Int?) {
    searchSelected = selected
    // 0 件だった検索を止めた合図は、総数 0 に続く「位置なし」で見分け、件数を未確定に戻す。
    if selected == nil, searchTotal == 0 { searchTotal = nil }
    searchBar?.updateCount(selected: searchSelected, total: searchTotal)
  }
}
