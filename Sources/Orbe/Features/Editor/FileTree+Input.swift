import AppKit

/// 行内入力——新しく作る項目の名前か、在る項目の新しい名前を、ツリーの行の中で打つ。同時に出るのは 1 つ。
extension FileTree {
  enum InputPurpose: Equatable {
    /// フォルダ（相対パス。根は空）の直下に新しく作る。
    case create(in: String)
    /// 項目（相対パス）の名前を変える。
    case rename(String)
  }

  /// 行内入力の状態。打ちかけの名前もここに持つ——view の寿命（容器が行を捨てて作り直す）に依らない。
  struct InlineInput: Equatable {
    let purpose: InputPurpose
    let isDirectory: Bool
    /// 出すたびに進む番号。行の同一性を出すたびに作り直し、取り消しを「その入力がまだ出ている間」に限る
    /// ——古い入力の blur が新しい入力を消さない。
    let generation: Int
    var name = ""

    /// 入力行を置くフォルダ（相対パス。根は空）。
    var directory: String {
      switch purpose {
      case .create(let directory): directory
      case .rename(let path): FileTree.parent(of: path)
      }
    }

    /// 名前を変える項目（相対パス。新しく作る入力なら nil）。
    var renamedPath: String? {
      if case .rename(let path) = purpose { return path }
      return nil
    }

    /// 入力欄にフォーカスが入ったときの選択。名前が元のままなら、ファイルは最後の拡張子を除いた部分、フォルダは全体。打ちかけと
    /// 新しく作る入力では nil（全選択）。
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

  /// `directory`（根は空）の一覧を、今ディスクから読めるか。
  func canRead(_ directory: String) -> Bool {
    (try? files?.entries(of: url(of: directory))) != nil
  }

  /// `directory`（根は空）の直下に作る行内入力を出す。
  func beginNew(isDirectory: Bool, in directory: String) {
    begin(.create(in: directory), isDirectory: isDirectory, name: "")
  }

  /// `path` の名前を変える行内入力を、その行（連なりの段なら連なりの行）と入れ替えて出す。
  func beginRename(_ path: String, isDirectory: Bool) {
    begin(.rename(path), isDirectory: isDirectory, name: Self.name(of: path))
    endRenameIfRowIsGone()
  }

  /// 絞り込みを解き、入力行を置くフォルダまでを開いて出す。
  private func begin(_ purpose: InputPurpose, isDirectory: Bool, name: String) {
    setFilterText("")
    inputGeneration += 1
    let next = InlineInput(
      purpose: purpose, isDirectory: isDirectory, generation: inputGeneration, name: name)
    for folder in Self.ancestors(of: next.directory) + [next.directory] { expand(folder) }
    input = next
  }

  /// 打ちかけの名前。
  func setInputName(_ name: String) {
    input?.name = name
  }

  /// 名前を確定する。空・`/` 入り・作れない・改名できない名前は beep して入力に留まる（false）。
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
      NSSound.beep()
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

  /// 既に在れば作らない。作った変化は監視が拾うが、体感のため親をその場で取り直す。ファイルなら `onCreated` で開く。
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

  /// 行内入力を取り消す。その世代がまだ出ているときだけ（古い入力の blur は今の入力に触れない）。
  func cancelInput(_ generation: Int) {
    guard input?.generation == generation else { return }
    input = nil
  }

  /// 出ている行内入力を取り消す（サイドバーを閉じる・cd）。
  func cancelInput() {
    input = nil
  }

  /// 名前を変える項目の行が無くなっていれば、入力を終える。
  func endRenameIfRowIsGone() {
    guard input?.renamedPath != nil, !rows.contains(where: \.isInput) else { return }
    input = nil
  }
}
