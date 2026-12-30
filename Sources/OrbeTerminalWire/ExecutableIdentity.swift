import Foundation
import Security

public enum ExecutableIdentity {
  // Security は、動いているプロセスの値も、そのファイルから読む。ファイルが置き換わった後に読むと、新しいファイルの値になる。
  public static func ofThisProcess() -> String? {
    var process: SecCode?
    var file: SecStaticCode?
    guard SecCodeCopySelf([], &process) == errSecSuccess, let process,
      SecCodeCopyStaticCode(process, [], &file) == errSecSuccess
    else { return nil }
    return file.flatMap(directoryHash)
  }

  public static func of(_ executable: URL) -> String? {
    var file: SecStaticCode?
    guard SecStaticCodeCreateWithPath(executable as CFURL, [], &file) == errSecSuccess
    else { return nil }
    return file.flatMap(directoryHash)
  }

  private static func directoryHash(of file: SecStaticCode) -> String? {
    var information: CFDictionary?
    guard SecCodeCopySigningInformation(file, [], &information) == errSecSuccess,
      let hash = (information as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
    else { return nil }
    return hash.map { String(format: "%02x", $0) }.joined()
  }
}
