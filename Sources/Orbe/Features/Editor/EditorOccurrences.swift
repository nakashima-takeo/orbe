import Foundation
import OrbeEditorCore

@MainActor
final class EditorOccurrences {
  static let wordDelay: TimeInterval = 0.05

  private(set) weak var document: EditorDocument?
  private(set) var selectionOccurrences: [NSRange] = []
  private var selectionRequest: AnalysisRequest?
  private var wordRequest: AnalysisRequest?
  private(set) var wordOccurrences: [NSRange] = []
  private var findNeedle: String?
  private var findFieldFocused = false
  private var surfaceFocused = false
  let wordDelay = EditorDelay()
  private var textChangedThisTurn = false

  func bind(_ document: EditorDocument?, focused: Bool) {
    guard document !== self.document else { return }
    clearWord()
    selectionRequest = nil
    setSelectionOccurrences([])
    self.document = document
    surfaceFocused = document != nil && focused
    updateSelectionOccurrences()
    if surfaceFocused { scheduleWord() }
  }

  func selectionDidChange() {
    updateSelectionOccurrences()
    guard surfaceFocused, !textChangedThisTurn else { return }
    wordRequest = nil
    if let caret = document?.surface.selectedRange,
      wordOccurrences.contains(where: {
        $0.location <= caret.location && NSMaxRange(caret) <= NSMaxRange($0)
      })
    {
      return
    }
    scheduleWord()
  }

  func textDidChange() {
    guard document != nil else { return }
    textChangedThisTurn = true
    DispatchQueue.main.async { [weak self] in self?.textChangedThisTurn = false }
    clearWord()
  }

  func focusDidChange(surfaceFocused: Bool, insideFace: Bool) {
    self.surfaceFocused = surfaceFocused
    if surfaceFocused {
      scheduleWord()
    } else if !insideFace {
      clearWord()
    }
  }

  func findStateDidChange(needle: String?, fieldFocused: Bool) {
    findNeedle = needle
    findFieldFocused = fieldFocused
    updateSelectionOccurrences()
  }

  func didFindSelectionOccurrences(_ request: AnalysisRequest, _ ranges: [NSRange]) {
    guard request == selectionRequest else { return }
    selectionRequest = nil
    setSelectionOccurrences(ranges)
  }

  func didFindWordOccurrences(_ request: AnalysisRequest, _ ranges: [NSRange]) {
    guard request == wordRequest else { return }
    wordRequest = nil
    wordOccurrences = ranges
    document?.surface.setHighlights(ranges, for: .wordOccurrence)
  }

  private func updateSelectionOccurrences() {
    guard let document else { return }
    let selections = document.surface.cursorSelections
    let continuation = document.surface.searchContinuation
    guard
      continuation != nil
        || selections.allSatisfy({ $0.length <= Occurrences.maxSelectionLength }),
      let question = SearchQuestion.of(selections, continuing: continuation, in: document.text),
      (question.needle as NSString).length <= Occurrences.maxSelectionLength
    else {
      selectionRequest = nil
      setSelectionOccurrences([])
      return
    }
    let request = AnalysisRequest.selectionOccurrences(
      question, selections: selections, findNeedle: findNeedle, findFieldFocused: findFieldFocused)
    guard request != selectionRequest else { return }
    selectionRequest = request
    document.analyze(request)
  }

  private func setSelectionOccurrences(_ ranges: [NSRange]) {
    selectionOccurrences = ranges
    document?.surface.setHighlights(ranges, for: .selectionOccurrence)
  }

  private func scheduleWord() {
    wordDelay.run(after: Self.wordDelay) { [weak self] in self?.updateWord() }
  }

  private func updateWord() {
    guard let document, surfaceFocused else { return }
    guard let word = document.word(at: document.surface.selectedRange) else {
      wordRequest = nil
      wordOccurrences = []
      document.surface.setHighlights([], for: .wordOccurrence)
      return
    }
    let request = AnalysisRequest.wordOccurrences(word)
    wordRequest = request
    document.analyze(request)
  }

  private func clearWord() {
    wordDelay.cancel()
    wordRequest = nil
    wordOccurrences = []
    document?.surface.setHighlights([], for: .wordOccurrence)
  }
}
