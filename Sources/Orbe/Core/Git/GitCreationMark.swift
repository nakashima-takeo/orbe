import Foundation

/// Orbe が作ったブランチとフォルダに付ける印。名前と場所が同じだけの、使用者が作ったものと見分ける。
///
/// 空いていることを確かめてから作っても、その間に使用者が同じものを作りうる。無いときだけ成功する操作で作り、続けて印を付ける。
/// 消して作り直したものには、印が残らない。
struct GitCreationMark {
  /// 印を持つ、フォルダの拡張属性の名前。
  private static let attribute = "dev.orbe.created-by"

  /// 作成者（`job run <実行の ID>` など）。
  let creator: String

  /// ブランチの印にする、作ったときの reflog のメッセージ。
  var reflogMessage: String { "orbe: created by \(creator)" }

  /// 印の付いた空のフォルダを作る。成功なら nil、失敗なら理由。`path` に何かがあれば失敗する。
  func createFolder(at path: String) -> GitFailure? {
    do {
      try FileManager.default.createDirectory(
        atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    } catch { return .reason(error.localizedDescription) }
    guard mkdir(path, 0o777) == 0 else { return Self.failure(errno, at: path) }
    let value = Array(creator.utf8)
    guard setxattr(path, Self.attribute, value, value.count, 0, XATTR_NOFOLLOW) == 0 else {
      let failure = Self.failure(errno, at: path)
      rmdir(path)
      return failure
    }
    return nil
  }

  func isOn(folder path: String) -> Bool {
    let expected = Array(creator.utf8)
    var value = [UInt8](repeating: 0, count: expected.count)
    return getxattr(path, Self.attribute, &value, value.count, 0, XATTR_NOFOLLOW) == value.count
      && value == expected
  }

  private static func failure(_ code: Int32, at path: String) -> GitFailure {
    .reason("\(path): \(String(cString: strerror(code)))")
  }
}
