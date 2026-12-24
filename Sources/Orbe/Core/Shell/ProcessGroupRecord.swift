import Darwin
import Foundation

/// プロセスグループの番号が、最後にいつ自分のものだったかを残すファイル。
///
/// グループにプロセスが 1 つでも残っている間と、先頭のプロセスを回収するまでの間、macOS はその番号を新しいプロセスに使わない。記録した時刻までに
/// 始まったプロセスが今もグループにいれば、番号は使い回されていない。起動した側が先に消えても、残ったものが自分のものだと証明できる
/// （`LeftoverProcessGroup`）。
///
/// 時刻は、Mac の起動から数える時計（`mach_absolute_time`）で持つ。1970 年から数える時計は戻ることがあり、後から始まった無関係なプロセスが、
/// 記録した時刻より前に始まったように見える。Mac を再起動すると数え直すので、起動ごとの ID と組で書く。
struct ProcessGroupRecord: Hashable, Sendable {
  let file: URL

  private static let bootSession: String? = {
    var size = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0 else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
    return String(bytes: buffer.prefix { $0 != 0 }, encoding: .utf8)
  }()

  /// 記録した時刻。ファイルが無いか、読めないか、Mac を再起動する前のものなら nil。
  var time: UInt64? {
    guard let bootSession = Self.bootSession,
      let text = try? String(contentsOf: file, encoding: .utf8),
      text.hasPrefix("\(bootSession) "), text.utf8.count == Self.text(bootSession, 0).utf8.count
    else { return nil }
    return UInt64(text.dropFirst(bootSession.count + 1), radix: 16)
  }

  /// 記録がある。起動した側が片付け終えると消すので、無ければ、グループは残っていない。
  var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

  /// 作って、今の時刻を書く。
  func create() throws(POSIXError) {
    try write(mach_absolute_time(), O_CREAT | O_TRUNC)
  }

  /// 時刻を書き換える。書けなくても、書いてある時刻は正しい。
  func update(to time: UInt64) {
    try? write(time, 0)
  }

  func remove() { unlink(file.path) }

  /// 同じ長さの内容で上書きするので、空き容量が無くても書き換えられる。
  private func write(_ time: UInt64, _ flags: Int32) throws(POSIXError) {
    guard let bootSession = Self.bootSession else { throw POSIXError(.ENOTSUP) }
    let descriptor = open(file.path, O_WRONLY | O_CLOEXEC | flags, 0o600)
    guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    defer { close(descriptor) }
    let bytes = Array(Self.text(bootSession, time).utf8)
    guard Darwin.write(descriptor, bytes, bytes.count) == bytes.count else {
      throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }
  }

  private static func text(_ bootSession: String, _ time: UInt64) -> String {
    let digits = String(time, radix: 16)
    return "\(bootSession) \(String(repeating: "0", count: 16 - digits.count))\(digits)"
  }
}
