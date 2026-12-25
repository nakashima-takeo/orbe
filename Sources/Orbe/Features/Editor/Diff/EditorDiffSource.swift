import Foundation
import OrbeEditorCore

@MainActor
protocol EditorDiffSource: AnyObject {
  var onChange: ((EditorDiff.SourceChange) -> Void)? { get set }
  var document: EditorDocument? { get }
  func resolve() -> EditorDiff.Resolution
  var isCaughtUp: Bool { get }

  func replaceDocument(with next: EditorDocument) -> Bool
  func documentDirtyDidChange()
  func beginWatching()
  func endWatching()
}

extension EditorDiffSource {
  var document: EditorDocument? { nil }
  func replaceDocument(with next: EditorDocument) -> Bool { false }
  func documentDirtyDidChange() {}
}

extension EditorDiffSource {
  func beginWatching() {}
  func endWatching() {}
}

extension EditorDiff {
  enum Resolution {
    case wait
    case unavailable(Unavailable)
    case revisions(SideTexts, isSubmodule: Bool = false)
    case revisionsReplacing(SideTexts, isSubmodule: Bool = false)
    case document(base: String)
    case documentReplacing(old: String?, isSubmodule: Bool = false)
    case layeredDocument(LayeredDocument)
    case layeredRevisions(LayeredRevisions)
  }

  enum SourceChange {
    case material
    case document(previous: EditorDocument?)
  }
}

@MainActor
final class RootFilesCatchUp {
  private var awaited = 2
  private(set) var resolvedAfterSettling = false

  init(_ files: RootFiles, settled: @escaping () -> Void) {
    let done: () -> Void = { [weak self] in
      guard let self else { return }
      awaited -= 1
      if awaited == 0 { settled() }
    }
    files.requestStatusRefresh(then: done)
    files.requestVersionRefresh(then: done)
  }

  func willResolve() {
    if awaited == 0 { resolvedAfterSettling = true }
  }
}

extension EditorDiff {
  static func subproject(_ commit: String, dirty: Bool = false) -> String {
    "Subproject commit " + commit + (dirty ? "-dirty" : "")
  }

  static func sideText(_ state: RootFiles.VersionState) -> String? {
    switch state {
    case .text(let text): text
    case .submodule(let commit): subproject(commit)
    case .intentToAdd, .absent, .notText, .failed: nil
    }
  }

  static func resolution(old: GitVersionText, new: GitVersionText) -> Resolution {
    var texts: [String?] = []
    var isSubmodule = false
    for version in [old, new] {
      switch version {
      case .failed: return .unavailable(.failed)
      case .absent: texts.append(nil)
      case .submodule(let commit):
        isSubmodule = true
        texts.append(subproject(commit))
      case .present(let data):
        guard let text = String(data: data, encoding: .utf8) else { return .unavailable(.notText) }
        texts.append(text)
      }
    }
    guard texts[0] != nil || texts[1] != nil else { return .unavailable(.nowhere) }
    let sides = SideTexts(old: texts[0], new: texts[1])
    return replaces(old, new)
      ? .revisionsReplacing(sides, isSubmodule: isSubmodule)
      : .revisions(sides, isSubmodule: isSubmodule)
  }

  private static func replaces(_ old: GitVersionText, _ new: GitVersionText) -> Bool {
    switch (old, new) {
    case (.present, .submodule), (.submodule, .present): true
    default: false
    }
  }
}
