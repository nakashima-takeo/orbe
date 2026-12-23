import Foundation
import OrbeEditorCore

/// 一覧・新規作成・改名・`.gitignore` への追記。
extension RootFiles {
  struct Entry: Equatable {
    let name: String
    let url: URL
    /// symlink は辿らない（リンク自体の種類）。
    let isDirectory: Bool
  }

  enum Error: Swift.Error, Equatable {
    case alreadyExists(URL)
  }

  /// 実体のパス `url` の根からの相対パス（根の外なら nil）。
  func relativePath(of url: URL) -> String? {
    let path = GitWorktreeRoot.normalizedPath(url.path)
    guard path.hasPrefix(root + "/") else { return nil }
    return String(path.dropFirst(root.count + 1))
  }

  /// 名前 `name` の項目を一覧に出すか。`.git` は、フォルダでもファイル（worktree・サブモジュールの印や、壊れた `.git`）でも
  /// 出さない。ツリーの一覧・連なりの先読み・絞り込みの対象の走査が、この 1 つの判定で数える。
  nonisolated static func isListed(_ name: String) -> Bool {
    name != ".git"
  }

  /// ディレクトリの中身（`.git` を除く。ドットファイルは含む）。名前順（`FileNameOrder`——検索結果と同じ比べ方）。
  /// 種別は 1 件ずつ属性辞書（`attributesOfItem`。owner / group の名前解決まで走る）で取ると数千件で
  /// main が止まるので、resource value で取る。URL は呼び手の綴り（正準形）で組み直す——一覧が返す URL は
  /// 実パス（`/private/…`）になる。
  func entries(of directory: URL) throws -> [Entry] {
    try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: []
    )
    .filter { Self.isListed($0.lastPathComponent) }
    .map { found in
      let name = found.lastPathComponent
      let isDirectory =
        (try? found.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
      return Entry(
        name: name, url: directory.appendingPathComponent(name, isDirectory: isDirectory),
        isDirectory: isDirectory)
    }
    .sorted { FileNameOrder.precedes($0.name, $1.name) }
  }

  /// フォルダ `directory` の中身（`.git` を除く）がフォルダ 1 つだけなら、その名前。読むのは多くて 2 件で、symlink は
  /// フォルダと数えない（`entries(of:)` と同じ土俵）。読めなければ nil。裏で呼ぶ。
  nonisolated static func onlyChildDirectory(of directory: URL) -> String? {
    var only: String?
    var isOnly = true
    forEachChild(of: directory.path) { name, isDirectory in
      guard only == nil, isDirectory else {
        isOnly = false
        return false
      }
      only = name
      return true
    }
    return isOnly ? only : nil
  }

  /// フォルダ `path` の中身のうち一覧に出すもの（`isListed`）を 1 件ずつ、名前とフォルダか（symlink はフォルダと数えない）で
  /// `body` へ渡す。`body` が false を返したらそこで止める。UTF-8 として読めない名前は飛ばす。読めなければ何も渡さない。
  nonisolated static func forEachChild(of path: String, _ body: (String, Bool) -> Bool) {
    guard let stream = opendir(path) else { return }
    defer { closedir(stream) }
    while let entry = readdir(stream) {
      guard let name = String(validating: DirectoryEntry.nameBytes(entry), as: UTF8.self),
        name != ".", name != "..", isListed(name)
      else {
        continue
      }
      var type = entry.pointee.d_type
      if type == UInt8(DT_UNKNOWN) {
        // `d_type` を返さないファイルシステムでは、symlink を辿らずに種類を引く。
        var info = stat()
        guard lstat(path + "/" + name, &info) == 0 else { continue }
        type = info.st_mode & S_IFMT == S_IFDIR ? UInt8(DT_DIR) : UInt8(DT_REG)
      }
      if !body(name, type == UInt8(DT_DIR)) { return }
    }
  }

  /// 空ファイルを作る。既に在れば失敗。中間ディレクトリは作らない。
  func createFile(at url: URL) throws {
    do {
      try Data().write(to: url, options: .withoutOverwriting)
    } catch CocoaError.fileWriteFileExists {
      throw Error.alreadyExists(url)
    }
  }

  /// フォルダを作る。既に在れば失敗。中間ディレクトリは作らない。
  func createDirectory(at url: URL) throws {
    guard !Self.exists(url) else { throw Error.alreadyExists(url) }
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  }

  /// 根の `.gitignore` の末尾に 1 行を足し、status を取り直す。
  func appendToGitIgnore(_ line: String) throws {
    try GitIgnoreFile.append(
      line, to: URL(fileURLWithPath: root).appendingPathComponent(".gitignore"))
    requestStatusRefresh()
  }

  /// ディスクの項目を改名する。先に何か在れば上書きせずに失敗する（同じ項目の大文字と小文字だけの変更は通る）。symlink は
  /// リンク自体を改名する。確かめるのと改名を 1 回で行う——分けると、その間に外でできたファイルを消す。1 回で行う手段の無い
  /// ファイルシステムでだけ分ける。
  nonisolated static func move(_ move: PathMove) throws {
    if renamex_np(move.from, move.to, UInt32(RENAME_EXCL)) == 0 { return }
    let code = errno
    guard code == ENOTSUP else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
    try FileManager.default.moveItem(atPath: move.from, toPath: move.to)
  }

  /// 一覧と同じ土俵（symlink を辿らない）。`fileExists` は辿るので、壊れた symlink を「無い」と見る。
  private static func exists(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
  }
}
