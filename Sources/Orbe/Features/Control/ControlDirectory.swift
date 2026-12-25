import Darwin

enum ControlDirectory {
  static func rejection(_ key: String, _ path: String?) -> ControlError? {
    guard let path, !exists(path) else { return nil }
    return ControlError(
      code: -32602, message: "invalid \(key): not an existing directory: \(path)")
  }

  static func exists(_ path: String) -> Bool {
    var st = stat()
    return stat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
  }
}
