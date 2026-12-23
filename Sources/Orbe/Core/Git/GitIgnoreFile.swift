import Foundation

/// `.gitignore` の末尾への、1 つのパスだけに当たる 1 行の追記。元の中身は読むだけで、書き直さない。
enum GitIgnoreFile {
  enum Error: Swift.Error, Equatable {
    /// 開けない・読めない（シンボリックリンク・フォルダ・権限が無い）。
    case unreadable
    /// 通常のファイルでない。
    case notRegularFile
    /// 中身に NUL がある（UTF-16 など、git が行として読めない文字コード）。
    case unsupportedEncoding
  }

  private static let newline = UInt8(ascii: "\n")
  private static let carriageReturn = UInt8(ascii: "\r")
  private static let space = UInt8(ascii: " ")
  private static let backslash = UInt8(ascii: "\\")
  /// パターンの中で特別な意味を持つ字。
  private static let special = Set("\\*?[".utf8)

  /// `.gitignore` のあるフォルダからの相対パス `path` だけに当たる 1 行（行末を除く）。1 行で書けない名前なら nil——改行を
  /// 含む名前と、CR で終わる名前（git が CR を行末の一部として捨て、別のファイルに当たりうる）。
  static func line(for path: String) -> String? {
    let bytes = Array(path.utf8)
    guard let last = bytes.last, last != carriageReturn, !bytes.contains(newline) else {
      return nil
    }
    let end = bytes.lastIndex { $0 != space }.map { $0 + 1 } ?? 0
    var line = Array("/".utf8)
    for byte in bytes[..<end] {
      if special.contains(byte) { line.append(backslash) }
      line.append(byte)
    }
    for _ in end..<bytes.count { line += [backslash, space] }
    return String(bytes: line, encoding: .utf8)
  }

  /// `file` の末尾に `line` を足す（無ければ作る）。行末は最後の改行に合わせ、末尾に改行が無ければ先に補う。
  static func append(_ line: String, to file: URL) throws {
    let descriptor = open(
      file.path, O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC,
      S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
    guard descriptor >= 0 else { throw Error.unreadable }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      throw Error.notRegularFile
    }
    let existing = try handle.readToEnd() ?? Data()
    guard !existing.contains(0) else { throw Error.unsupportedEncoding }
    let ending = lineEnding(of: existing)
    var addition = Data()
    if let last = existing.last, last != newline {
      addition += last == carriageReturn ? [newline] : ending
    }
    addition += Array(line.utf8) + ending
    try handle.write(contentsOf: addition)
  }

  private static func lineEnding(of data: Data) -> [UInt8] {
    guard let last = data.lastIndex(of: newline), last > data.startIndex,
      data[data.index(before: last)] == carriageReturn
    else { return [newline] }
    return [carriageReturn, newline]
  }
}
