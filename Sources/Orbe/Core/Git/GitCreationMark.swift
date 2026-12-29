import Foundation

struct GitCreationMark {
  private static let attribute = "dev.orbe.created-by"

  let creator: String

  var reflogMessage: String { "orbe: created by \(creator)" }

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
