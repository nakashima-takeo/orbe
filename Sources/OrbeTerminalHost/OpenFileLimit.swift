import OrbeHostPosix

public enum OpenFileLimit {
  public static func raise() {
    orbe_raise_open_file_limit()
  }
}
