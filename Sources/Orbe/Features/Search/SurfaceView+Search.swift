import AppKit

extension SurfaceView {
  func showSearch() {
    clearHoveredLink()
    if let bar = searchBar {
      bar.focusField()
      return
    }
    let bar = SearchBar(
      translucency: chromeTranslucency ?? ChromeTranslucency(),
      localization: localization ?? LocalizationStore(language: .systemDefault))
    bar.onNeedleChange = { [weak self] needle in self?.surface?.performBinding("search:\(needle)") }
    bar.onNext = { [weak self] in self?.surface?.performBinding("navigate_search:next") }
    bar.onPrev = { [weak self] in self?.surface?.performBinding("navigate_search:previous") }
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
    surface?.performBinding("end_search")
    searchBar?.removeFromSuperview()
    searchBar = nil
    searchSelected = nil
    searchTotal = nil
    updateLinkHoverTopTrailingReserved()
    window?.makeFirstResponder(self)
  }

  func updateSearchTotal(_ total: Int?) {
    let hadMatches = (searchTotal ?? 0) > 0
    searchTotal = total == 0 && hadMatches ? nil : total
    searchBar?.updateCount(selected: searchSelected, total: searchTotal)
  }
  func updateSearchSelected(_ selected: Int?) {
    searchSelected = selected
    if selected == nil, searchTotal == 0 { searchTotal = nil }
    searchBar?.updateCount(selected: searchSelected, total: searchTotal)
  }
}
