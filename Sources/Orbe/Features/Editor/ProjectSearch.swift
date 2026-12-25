import AppKit
import OrbeEditorCore
import os

@MainActor @Observable
final class ProjectSearch {
  static let typingDelay: TimeInterval = 0.3
  static let progressDelay: TimeInterval = 0.3
  static let slowAfter: TimeInterval = 2

  enum Phase: Equatable {
    case idle
    case searching
    case slow
    case done
  }

  enum Area: Equatable {
    case field
    case results
  }

  private(set) var query = SearchQuery()
  private(set) var phase = Phase.idle
  private(set) var showsProgress = false
  private(set) var error: Failure?

  enum Failure: Equatable {
    case invalidPattern
    case disk(GitGrep.Failure)
  }
  var results = ProjectSearchResults()
  var rowCount = 0
  var rowsVersion = 0
  var selection: RowID? {
    didSet { if selection != oldValue { onGroundChange() } }
  }
  var collapsed: Set<String> = []
  private(set) var focusedArea: Area?
  private(set) var focusRequest: Area?

  @ObservationIgnored private(set) var root: String
  @ObservationIgnored var documents: () -> [EditorDocument] = { [] }
  @ObservationIgnored var onOpen: (RowID, Opening) -> Void = { _, _ in }
  @ObservationIgnored var menu: (Row) -> NSMenu? = { _ in nil }
  @ObservationIgnored var onGroundChange: () -> Void = {}
  @ObservationIgnored var onQueryChange: () -> Void = {}
  @ObservationIgnored var onLeave: () -> Void = {}
  @ObservationIgnored let runner: GitRunner
  @ObservationIgnored let typingDelay = EditorDelay()
  @ObservationIgnored let progressDelay = EditorDelay()
  @ObservationIgnored let slowDelay = EditorDelay()
  @ObservationIgnored let navigation = RowNavigationThrottle()
  @ObservationIgnored private var run: ProjectSearchRun?
  @ObservationIgnored private(set) var compiled: CompiledSearchQuery?
  @ObservationIgnored private(set) var generation = 0
  @ObservationIgnored private var replacesOnArrival = false
  @ObservationIgnored var anchor: Anchor?
  @ObservationIgnored var searchedVersions: [String: Int] = [:]
  @ObservationIgnored var refreshDelays: [String: EditorDelay] = [:]
  @ObservationIgnored var refreshCancels: [String: OSAllocatedUnfairLock<Bool>] = [:]
  @ObservationIgnored var files: RootFiles?
  @ObservationIgnored var isLive = false {
    didSet { if isLive != oldValue { liveDidChange() } }
  }
  @ObservationIgnored var fileRowStarts: [Int] = []

  init(root: String, runner: GitRunner = .shared) {
    self.root = root
    self.runner = runner
    navigation.open = { [weak self] in self?.openSelectedMatch() }
  }

  deinit {
    run?.cancel()
  }

  var isSearching: Bool { phase == .searching || phase == .slow }

  func setPattern(_ pattern: String) {
    guard pattern != query.pattern else { return }
    query.pattern = pattern
    onQueryChange()
    guard !pattern.isEmpty else {
      typingDelay.cancel()
      clearResults()
      return
    }
    typingDelay.run(after: Self.typingDelay) { [weak self] in self?.search(typed: true) }
  }

  enum Option {
    case matchCase
    case wholeWord
    case regex
  }

  func toggle(_ option: Option) {
    switch option {
    case .matchCase: query.matchCase.toggle()
    case .wholeWord: query.wholeWord.toggle()
    case .regex: query.isRegex.toggle()
    }
    onQueryChange()
    search()
  }

  func restore(_ query: SearchQuery) {
    self.query = query
  }

  func seed(_ text: String) {
    query.pattern = query.isRegex ? SearchQuery.escaped(text) : text
    onQueryChange()
    search()
  }

  func search(typed: Bool = false) {
    typingDelay.cancel()
    stopRun()
    cancelRefreshes()
    generation += 1
    error = nil
    guard !query.isEmpty else {
      clearResults()
      return
    }
    let compiled: CompiledSearchQuery
    do {
      compiled = try query.compiled()
    } catch {
      clearResults()
      self.error = .invalidPattern
      return
    }
    self.compiled = compiled
    replacesOnArrival = true
    phase = .searching
    showsProgress = !typed
    if typed {
      progressDelay.run(after: Self.progressDelay) { [weak self] in
        guard let self, isSearching else { return }
        showsProgress = true
      }
    }
    slowDelay.run(after: Self.slowAfter) { [weak self] in
      guard let self, phase == .searching else { return }
      phase = .slow
    }
    let documents = searchableDocuments()
    searchedVersions = Dictionary(
      documents.map { ($0.path, $0.version) }, uniquingKeysWith: { first, _ in first })
    let current = generation
    let run = ProjectSearchRun(
      query: compiled, root: root, documents: documents, runner: runner
    ) { [weak self] batch in self?.receive(batch, generation: current) }
    self.run = run
    run.start()
  }

  func stop() {
    guard isSearching else { return }
    stopRun()
    settle(.done)
  }

  func dismiss(isRepeat: Bool = false) {
    guard !isRepeat else { return }
    if stopsOnDismiss {
      stop()
    } else {
      onLeave()
    }
  }

  var stopsOnDismiss: Bool { phase == .slow }

  func setRoot(_ root: String, searchNow: Bool) {
    guard root != self.root else { return }
    let wasLive = files != nil
    isLive = false
    self.root = root
    isLive = wasLive
    typingDelay.cancel()
    clearResults()
    if searchNow { search() }
  }

  private func receive(_ batch: ProjectSearchRun.Batch, generation: Int) {
    guard generation == self.generation else { return }
    if replacesOnArrival {
      replacesOnArrival = false
      replaceResults()
    }
    accept(batch.files)
    if batch.finished {
      run = nil
      error = batch.error.map(Failure.disk)
      settle(.done)
    }
    resultsDidChange()
  }

  private func stopRun() {
    run?.cancel()
    run = nil
  }

  private func settle(_ phase: Phase) {
    if replacesOnArrival {
      replacesOnArrival = false
      replaceResults()
    }
    self.phase = phase
    showsProgress = false
    progressDelay.cancel()
    slowDelay.cancel()
  }

  private func replaceResults() {
    results = ProjectSearchResults()
    collapsed = []
    select(nil)
    resultsDidChange()
  }

  private func clearResults() {
    stopRun()
    generation += 1
    compiled = nil
    error = nil
    cancelRefreshes()
    searchedVersions = [:]
    replacesOnArrival = false
    replaceResults()
    settle(.idle)
  }

  func resultsDidChange() {
    indexRows()
    onGroundChange()
  }

  func requestFocus(_ area: Area) {
    focusRequest = area
  }

  func focusRequestDidApply() {
    focusRequest = nil
  }

  func focusDidChange(_ area: Area, focused: Bool) {
    if area == .results, !focused { navigation.drop() }
    if focused {
      focusedArea = area
    } else if focusedArea == area {
      focusedArea = nil
    }
  }

  func panelDidHide() {
    navigation.drop()
    focusedArea = nil
  }
}
