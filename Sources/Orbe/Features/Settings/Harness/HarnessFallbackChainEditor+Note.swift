import SwiftUI

@MainActor
@Observable
final class HarnessFallbackNoteEditorModel {
  let targetKey: HarnessFallbackCandidateKey
  var draft: String {
    didSet { if draft != oldValue { submitError = nil } }
  }
  var submitError: String?
  var isFieldFocused = false

  @ObservationIgnored let onCommit: () -> Void
  @ObservationIgnored let onEscape: () -> Void

  init(
    candidate: HarnessFallbackCandidate, onCommit: @escaping () -> Void,
    onEscape: @escaping () -> Void
  ) {
    targetKey = candidate.key
    draft = candidate.note ?? ""
    self.onCommit = onCommit
    self.onEscape = onEscape
  }

  var normalizedDraft: Result<String?, HarnessFallbackCandidate.NoteValidationError> {
    HarnessFallbackCandidate.normalizeNote(draft)
  }

  var trimmedCount: Int {
    HarnessInstructionText.trimUnicodeWhitespace(draft).unicodeScalars.count
  }

  func errorMessage(_ l10n: LocalizationStore) -> String? {
    if case .failure(let error) = normalizedDraft { return error.message(l10n) }
    return submitError
  }
}

extension HarnessFallbackCandidate.NoteValidationError {
  func message(_ l10n: LocalizationStore) -> String {
    switch self {
    case .containsNewline: l10n.string(.settingsHarnessFallbackNoteErrNewline)
    case .containsForbiddenCharacter: l10n.string(.settingsHarnessFallbackNoteErrForbidden)
    case .tooLong(let maxScalars):
      l10n.format(.settingsHarnessFallbackNoteErrTooLong, maxScalars)
    }
  }
}

@MainActor
extension HarnessFallbackChainEditor {
  var isNoteEditorOpen: Bool {
    if case .note = activeSubView { true } else { false }
  }

  func openNoteEditor(at index: Int) {
    let chain = storedChain
    guard chain.indices.contains(index) else { return }
    writeError = nil
    activeSubView = .note(
      HarnessFallbackNoteEditorModel(
        candidate: chain[index],
        onCommit: { [weak self] in self?.commitNote() },
        onEscape: { [weak self] in self?.closeSubView() }))
    host.requestRebuild(refocus: true)
  }

  func renderNoteEditor(_ model: HarnessFallbackNoteEditorModel, into palette: PaletteModel) {
    let l10n = host.localization
    let target = HarnessModelPairParts.modelPair(
      kind: model.targetKey.kind, model: model.targetKey.model)
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.breadcrumb = l10n.string(.settingsHarnessFallbackNoteCrumb)
    palette.headerPills = [PaletteModel.HeaderPill(label: target.plainText)]
    palette.segments = []
    palette.caption = ""
    palette.rows = []
    palette.customBody = AnyView(HarnessFallbackNoteEditorView(model: model))
    palette.customBodyFocusesCard = false
    palette.hint = l10n.string(.settingsHarnessFallbackNoteHint)
  }

  func commitNote() {
    guard case .note(let model) = activeSubView, case .success(let note) = model.normalizedDraft
    else { return }
    var chain = storedChain
    guard let index = chain.firstIndex(where: { $0.key == model.targetKey }),
      chain[index].note != note
    else {
      closeSubView()
      return
    }
    chain[index] = HarnessFallbackCandidate(
      kind: model.targetKey.kind, model: model.targetKey.model, note: note)
    if save(chain, from: .candidate(index), selecting: .candidate(index)) {
      activeSubView = .list
    }
    host.requestRebuild(refocus: true)
  }
}
