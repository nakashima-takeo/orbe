import Darwin

/// 呼び出し側が渡したフォルダの実在チェック。
enum ControlDirectory {
  /// `path` が実在するフォルダでなければ、要求の `key` を示す拒否のエラー（-32602）。省略（nil）は確かめない。
  static func rejection(_ key: String, _ path: String?) -> ControlError? {
    guard let path, !exists(path) else { return nil }
    return ControlError(
      code: -32602, message: "invalid \(key): not an existing directory: \(path)")
  }

  /// シンボリックリンクを辿った先が実在するフォルダか。
  static func exists(_ path: String) -> Bool {
    var st = stat()
    return stat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
  }
}
