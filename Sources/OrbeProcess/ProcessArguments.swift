import Darwin
import Foundation

public struct ProcessArguments {
  public let executablePath: String
  public let arguments: [String]
  public let environment: [String]

  public init?(pid: pid_t) {
    var name = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    let header = MemoryLayout<Int32>.size
    guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0, size > header else { return nil }
    let argumentCount = buffer.withUnsafeBytes { Int($0.load(as: Int32.self)) }
    let strings = buffer[header..<size].split(separator: 0, omittingEmptySubsequences: false)
    let argumentsAndEnvironment = strings.dropFirst().drop(while: \.isEmpty)
    executablePath = String(bytes: strings[0], encoding: .utf8) ?? ""
    arguments = argumentsAndEnvironment.prefix(argumentCount)
      .map { String(bytes: $0, encoding: .utf8) ?? "" }
    environment = argumentsAndEnvironment.dropFirst(argumentCount)
      .compactMap { String(bytes: $0, encoding: .utf8) }
  }
}
