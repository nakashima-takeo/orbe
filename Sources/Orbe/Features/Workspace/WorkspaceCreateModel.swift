import Foundation

@Observable final class WorkspaceCreateModel {
  enum Source { case folder, clone }
  enum CloneState { case idle, running, failed(String) }
  typealias CloneRunner = (String, String, @escaping (GitFailure?) -> Void) -> Void

  private(set) var source: Source = .folder
  var path: String
  private(set) var cloneURL: String = ""
  private(set) var cloneDir: String
  private(set) var name: String?
  private(set) var cloneState: CloneState = .idle
  var suggestions: [FolderSuggestion] = []
  var highlighted = 0
  var focusToken = 0

  var onCreate: (String, String) -> Void = { _, _ in }
  var onClone: CloneRunner = { _, _, _ in }
  var onDismiss: () -> Void = {}

  private let localization: LocalizationStore

  init(
    path: String, name: String? = nil,
    localization: LocalizationStore = LocalizationStore(language: .systemDefault)
  ) {
    self.path = path
    self.cloneDir = path
    self.name = name
    self.localization = localization
  }

  var linked: Bool { name == nil }
  var derivedName: String {
    let last = ((path as NSString).expandingTildeInPath as NSString).lastPathComponent
    return last.isEmpty ? "workspace" : last
  }
  var cloneDerivedName: String {
    let trimmed = cloneURL.trimmingCharacters(in: .whitespaces)
    var last = String(trimmed.split(separator: "/").last ?? "")
    if last.hasSuffix(".git") { last = String(last.dropLast(4)) }
    return last.isEmpty ? "workspace" : last
  }
  var sourceDerivedName: String {
    switch source {
    case .folder: return derivedName
    case .clone: return cloneDerivedName
    }
  }
  var curName: String { linked ? sourceDerivedName : (name ?? "") }
  var cloneFinalDest: String {
    (cloneDir as NSString).appendingPathComponent(curName)
  }
  var pathExists: Bool { Self.isExistingDirectory(path) }
  var cloneParentExists: Bool { Self.isExistingDirectory(cloneDir) }
  var isCloning: Bool {
    if case .running = cloneState { return true }
    return false
  }
  var cloneError: String? {
    if case .failed(let message) = cloneState { return message }
    return nil
  }
  var canCreate: Bool {
    switch source {
    case .folder:
      return pathExists && !curName.trimmingCharacters(in: .whitespaces).isEmpty
    case .clone:
      return !cloneURL.trimmingCharacters(in: .whitespaces).isEmpty
        && cloneParentExists
        && !curName.trimmingCharacters(in: .whitespaces).isEmpty
    }
  }

  private static func isExistingDirectory(_ path: String) -> Bool {
    var isDir: ObjCBool = false
    let expanded = (path as NSString).expandingTildeInPath
    return FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) && isDir.boolValue
  }

  func focus() { focusToken &+= 1 }

  func setSource(_ newValue: Source) {
    source = newValue
    cloneState = .idle
    focusToken &+= 1
  }

  func setCloneURL(_ newValue: String) {
    guard newValue != cloneURL else { return }
    cloneURL = newValue
  }

  func setCloneDir(_ newValue: String) {
    guard newValue != cloneDir else { return }
    cloneDir = newValue
  }

  func setPath(_ newValue: String) {
    guard newValue != path else { return }
    path = newValue
    refreshSuggestions()
  }

  func setName(_ newValue: String) {
    name = newValue
  }

  func relink() { name = nil }

  func moveHighlight(_ direction: Int) {
    guard !suggestions.isEmpty else { return }
    highlighted = (highlighted + direction + suggestions.count) % suggestions.count
  }

  func jumpHighlight(_ d: Int) {
    guard !suggestions.isEmpty else { return }
    highlighted = d < 0 ? 0 : suggestions.count - 1
  }

  @discardableResult
  func acceptSuggestion() -> Bool {
    guard suggestions.indices.contains(highlighted) else { return false }
    path = (suggestions[highlighted].fullPath as NSString).abbreviatingWithTildeInPath
    highlighted = 0
    suggestions = []
    focusToken &+= 1
    return true
  }

  @discardableResult
  func dismissSuggestions() -> Bool {
    guard !suggestions.isEmpty else { return false }
    suggestions = []
    highlighted = 0
    return true
  }

  func submit() {
    guard canCreate else { return }
    switch source {
    case .folder:
      onCreate(path, curName)
    case .clone:
      guard !isCloning else { return }
      cloneState = .running
      let finalDest = cloneFinalDest
      let createdName = curName
      let expandedDest = (finalDest as NSString).expandingTildeInPath
      onClone(cloneURL.trimmingCharacters(in: .whitespaces), expandedDest) { [weak self] failure in
        guard let self else { return }
        if let failure {
          switch failure {
          case .timedOut: self.cloneState = .failed(self.localization.string(.gitTimedOut))
          case .reason(let reason): self.cloneState = .failed(reason)
          }
        } else {
          self.cloneState = .idle
          self.onCreate(finalDest, createdName)
        }
      }
    }
  }

  private func refreshSuggestions() {
    let requested = path
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = FolderSuggestions.compute(input: requested)
      DispatchQueue.main.async {
        guard let self, self.path == requested else { return }
        self.suggestions = result
        if self.highlighted >= result.count { self.highlighted = 0 }
      }
    }
  }
}
