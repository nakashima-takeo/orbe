import Darwin
import Foundation

struct ProcessGroupRecord: Hashable, Sendable {
  let file: URL

  private static let bootSession: String? = {
    var size = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0 else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
    return String(bytes: buffer.prefix { $0 != 0 }, encoding: .utf8)
  }()

  var time: UInt64? {
    guard let bootSession = Self.bootSession,
      let text = try? String(contentsOf: file, encoding: .utf8),
      text.hasPrefix("\(bootSession) "), text.utf8.count == Self.text(bootSession, 0).utf8.count
    else { return nil }
    return UInt64(text.dropFirst(bootSession.count + 1), radix: 16)
  }

  var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

  func create() throws(POSIXError) {
    try write(mach_absolute_time(), O_CREAT | O_TRUNC)
  }

  func update(to time: UInt64) {
    try? write(time, 0)
  }

  func remove() { unlink(file.path) }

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
