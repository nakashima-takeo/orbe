import OrbeHostPosix

public enum OpenFileLimit {
  public static func raise() {
    orbe_raise_open_file_limit()
  }

  // 上げた上限は、プロセスを入れ替えた後も残る。
  static var original: UInt64 {
    get { orbe_original_open_file_limit() }
    set { orbe_set_original_open_file_limit(newValue) }
  }
}
