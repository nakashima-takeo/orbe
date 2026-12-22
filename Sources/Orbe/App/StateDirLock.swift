import Darwin
import Foundation

/// state ディレクトリの専有。1 つの state ディレクトリを使う GUI プロセスを同時に 1 つに保つ。
/// 値が生きている間だけ専有し、プロセスが消えれば OS が外す。
///
/// ファイル名と `flock` という方式は、版の違う Orbe どうしが互いの専有を見るための契約。
final class StateDirLock {
  enum Acquisition {
    case acquired(StateDirLock)
    /// 別のプロセスが専有している。プロセス番号は、読めなければ nil。
    case held(by: pid_t?)
    /// 専有の有無を確かめられない（ロックファイルを作れない・ファイルシステムがロックに対応しない等）。
    case unavailable(String)
  }

  private static let fileName = "instance.lock"

  private let fd: Int32

  private init(fd: Int32) {
    self.fd = fd
  }

  deinit {
    close(fd)
  }

  static func acquire(in directory: URL) -> Acquisition {
    let path = directory.appendingPathComponent(fileName).path
    // O_CLOEXEC が無いと、タブのシェルやハーネスの子プロセスが fd を引き継ぎ、Orbe が消えても子が生きている間は
    // 専有が外れず、次の起動を妨げる。
    let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return .unavailable("open \(path): \(String(cString: strerror(errno)))") }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      let error = errno
      defer { close(fd) }
      guard error == EWOULDBLOCK else {
        return .unavailable("flock \(path): \(String(cString: strerror(error)))")
      }
      return .held(by: readHolder(fd))
    }
    writeHolder(fd)
    return .acquired(StateDirLock(fd: fd))
  }

  private static func readHolder(_ fd: Int32) -> pid_t? {
    var buffer = [UInt8](repeating: 0, count: 32)
    let count = pread(fd, &buffer, buffer.count, 0)
    guard count > 0, let text = String(bytes: buffer.prefix(count), encoding: .utf8) else {
      return nil
    }
    return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// 先に空にする。書けなかったときに前の保持者の番号が残ると、その番号が再利用された無関係なアプリが前面に出る。
  private static func writeHolder(_ fd: Int32) {
    ftruncate(fd, 0)
    let bytes = Array("\(getpid())\n".utf8)
    pwrite(fd, bytes, bytes.count, 0)
  }
}
