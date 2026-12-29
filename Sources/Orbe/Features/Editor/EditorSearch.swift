import Foundation
import OrbeEditorCore

@MainActor
final class EditorSearch: EditorFinder {
  static let refreshDelay: TimeInterval = 0.1

  private struct Awaiting {
    var selectsFirst: Bool
    var step: Step?
  }

  private enum Step {
    case next
    case previous
  }

  private(set) var needle = ""
  private(set) var matches: [NSRange] = []
  private(set) weak var document: EditorDocument?
  private var start = 0
  private var revealed: NSRange?
  private var awaiting: Awaiting?
  private var matchesBelongToDocument = true
  var onCountChange: ((_ selected: Int?, _ total: Int, _ limited: Bool) -> Void)?
  var onMatchesChange: (() -> Void)?
  var onNeedleChange: (() -> Void)?
  let refreshDelay = EditorDelay()

  var current: Int? {
    guard let selection = document?.surface.selectedRange else { return nil }
    return TextSearch.exact(in: matches, selection: selection)
  }

  func bind(_ document: EditorDocument?) {
    guard document !== self.document else { return }
    self.document = document
    start = document?.surface.caretLocation ?? 0
    revealed = nil
    matches = []
    matchesBelongToDocument = false
    onMatchesChange?()
    search(selectingFirst: false)
  }

  func setNeedle(_ needle: String) {
    guard needle != self.needle else { return }
    self.needle = needle
    search(selectingFirst: true)
    onNeedleChange?()
  }

  func seed(_ needle: String) {
    self.needle = needle
    search(selectingFirst: false)
    onNeedleChange?()
  }

  func next() {
    guard awaiting == nil else {
      awaiting?.step = .next
      return
    }
    guard let document,
      let index = TextSearch.next(in: matches, from: document.surface.selectedRange)
    else { return }
    reveal(index)
  }

  func previous() {
    guard awaiting == nil else {
      awaiting?.step = .previous
      return
    }
    guard let document,
      let index = TextSearch.previous(in: matches, from: document.surface.selectedRange)
    else { return }
    reveal(index)
  }

  func textDidChange(_ edits: [VersionedEdit]) {
    guard !needle.isEmpty else { return }
    matches = EditSweep.batches(applied: edits.map(\.edit)).reduce(matches) { $1.track($0) }
    publish()
    refreshDelay.run(after: Self.refreshDelay) { [weak self] in
      guard let self, let document, !needle.isEmpty else { return }
      document.analyze(.find(needle))
    }
  }

  func didFind(_ needle: String, _ ranges: [NSRange]) {
    guard needle == self.needle else { return }
    matches = ranges
    matchesBelongToDocument = true
    publish()
    guard let awaited = awaiting else { return }
    awaiting = nil
    if awaited.selectsFirst, let index = TextSearch.first(in: matches, from: start) {
      reveal(index)
    }
    switch awaited.step {
    case .next: next()
    case .previous: previous()
    case nil: break
    }
  }

  func selectionDidChange() {
    guard let document else { return }
    if document.surface.selectedRange != revealed {
      start = document.surface.caretLocation
      revealed = nil
      awaiting?.selectsFirst = false
      awaiting?.step = nil
    }
    publish()
  }

  func close() {
    needle = ""
    matches = []
    matchesBelongToDocument = true
    awaiting = nil
    refreshDelay.cancel()
    onMatchesChange?()
    onNeedleChange?()
  }

  private func search(selectingFirst: Bool) {
    refreshDelay.cancel()
    guard let document, !needle.isEmpty else {
      awaiting = nil
      matches = []
      matchesBelongToDocument = document != nil
      publish()
      return
    }
    awaiting = Awaiting(selectsFirst: selectingFirst, step: nil)
    document.analyze(.find(needle))
  }

  private func publish() {
    pushCount()
    onMatchesChange?()
  }

  private func reveal(_ index: Int) {
    guard let document else { return }
    let match = matches[index]
    revealed = match
    document.surface.selectedRange = match
    document.surface.reveal(match, policy: .centerIfOutside)
  }

  private func pushCount() {
    guard matchesBelongToDocument else { return }
    onCountChange?(current.map { $0 + 1 }, matches.count, TextSearch.isLimited(matches))
  }

  var ground: (matches: [NSRange], current: NSRange?) {
    (matches, current.map { matches[$0] })
  }
}
