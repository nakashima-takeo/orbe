// 端末のプログラムや、端末ホストに預けたプログラムが伝えるフォルダー。ほかのプログラムの引数になり、端末にも出力される。
public enum ReportedFolder {
  private static let byteLimit = 4096

  public static func isUsable(_ path: String) -> Bool {
    path.hasPrefix("/") && path.utf8.count <= byteLimit
      && path.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control }
  }
}
