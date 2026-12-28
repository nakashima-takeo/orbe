import AppKit

extension FileTree {
  enum InputPurpose: Equatable {
    case create(in: String)
    case rename(String)
  }

  struct InlineInput: Equatable {
    let purpose: InputPurpose
    let isDirectory: Bool
    let generation: Int
    var name = ""

    var directory: String {
      switch purpose {
      case .create(let directory): directory
      case .rename(let path): FileTree.parent(of: path)
      }
    }

    var renamedPath: String? {
      if case .rename(let path) = purpose { return path }
      return nil
    }

    var initialSelection: NSRange? {
      guard let renamedPath, name == FileTree.name(of: renamedPath) else { return nil }
      let stem = isDirectory ? name : (name as NSString).deletingPathExtension
      return NSRange(location: 0, length: stem.utf16.count)
    }

    func moved(by move: PathMove) -> InlineInput {
      let purpose: InputPurpose =
        switch self.purpose {
        case .create(let directory): .create(in: move.destination(of: directory) ?? directory)
        case .rename(let path): .rename(move.destination(of: path) ?? path)
        }
      return InlineInput(
        purpose: purpose, isDirectory: isDirectory, generation: generation, name: name)
    }
  }

  func canRead(_ directory: String) -> Bool {
    (try? files?.entries(of: url(of: directory))) != nil
  }

  func beginNew(isDirectory: Bool, in directory: String) {
    begin(.create(in: directory), isDirectory: isDirectory, name: "")
  }

  func beginRename(_ path: String, isDirectory: Bool) {
    begin(.rename(path), isDirectory: isDirectory, name: Self.name(of: path))
    endRenameIfRowIsGone()
  }

  private func begin(_ purpose: InputPurpose, isDirectory: Bool, name: String) {
    setFilterText("")
    inputGeneration += 1
    let next = InlineInput(
      purpose: purpose, isDirectory: isDirectory, generation: inputGeneration, name: name)
    for folder in Self.ancestors(of: next.directory) + [next.directory] { expand(folder) }
    input = next
  }

  func setInputName(_ name: String) {
    input?.name = name
  }

  @discardableResult
  func commitInput() -> Bool {
    guard let input else { return false }
    let name = input.name.trimmingCharacters(in: .whitespaces)
    if let renamed = input.renamedPath.map(Self.name(of:)), renamed == name || renamed == input.name
    {
      self.input = nil
      return true
    }
    guard !name.isEmpty, !name.contains("/"), perform(input, name: name) else {
      SystemBeep.ring()
      return false
    }
    return true
  }

  private func perform(_ input: InlineInput, name: String) -> Bool {
    switch input.purpose {
    case .create(let directory):
      return create(name, isDirectory: input.isDirectory, in: directory)
    case .rename(let path):
      guard onRename?(PathMove(renaming: url(of: path).path, to: name)) == true else {
        return false
      }
      self.input = nil
      return true
    }
  }

  private func create(_ name: String, isDirectory: Bool, in directory: String) -> Bool {
    guard let files else { return false }
    let url = url(of: directory).appendingPathComponent(name, isDirectory: isDirectory)
    do {
      if isDirectory {
        try files.createDirectory(at: url)
      } else {
        try files.createFile(at: url)
      }
    } catch {
      return false
    }
    input = nil
    reload(directory)
    revealPath(Self.join(directory, name), isDirectory: isDirectory)
    if !isDirectory { onCreated?(url) }
    return true
  }

  func cancelInput(_ generation: Int) {
    guard input?.generation == generation else { return }
    input = nil
  }

  func cancelInput() {
    input = nil
  }

  func endRenameIfRowIsGone() {
    guard input?.renamedPath != nil, !rows.contains(where: \.isInput) else { return }
    input = nil
  }
}
