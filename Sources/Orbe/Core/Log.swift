import Foundation
import OrbePaths
import os

protocol LogPublicError: Error {
  var logPublicSummary: String { get }
}

enum Log {
  private static let subsystem = Bundle.main.bundleIdentifier ?? "dev.orbe"

  static let state = Logger(subsystem: subsystem, category: "state")
  static let sessionLog = Logger(subsystem: subsystem, category: "session-log")
  static let control = Logger(subsystem: subsystem, category: "control")
  static let editor = Logger(subsystem: subsystem, category: "editor")
  static let harness = Logger(subsystem: subsystem, category: "harness")
  static let harnessHook = Logger(subsystem: subsystem, category: "harness-hook")
  static let harnessPlugin = Logger(subsystem: subsystem, category: "harness-plugin")
  static let jobs = Logger(subsystem: subsystem, category: "jobs")
  static let home = Logger(subsystem: subsystem, category: "home")
  static let remote = Logger(subsystem: subsystem, category: "remote")
  static let push = Logger(subsystem: subsystem, category: "push")
  static let loginItem = Logger(subsystem: subsystem, category: "login-item")
  static let agent = Logger(subsystem: subsystem, category: "agent")
  static let terminal = Logger(subsystem: subsystem, category: "terminal")

  static func errorSummary(_ error: any Error) -> String {
    summary(error, remaining: 3)
  }

  static func posixSummary(_ code: Int32) -> String {
    OrbePaths.posixSummary(code)
  }

  private static func summary(_ error: any Error, remaining: Int) -> String {
    if let error = error as? any LogPublicError { return error.logPublicSummary }
    let nsError = error as NSError
    let head: String
    let domain = nsError.domain
    switch domain {
    case NSPOSIXErrorDomain:
      head =
        Int32(exactly: nsError.code).map(posixSummary) ?? "\(NSPOSIXErrorDomain) \(nsError.code)"
    case NSCocoaErrorDomain, NSURLErrorDomain, NSOSStatusErrorDomain, NSMachErrorDomain,
      "WKErrorDomain", "SMAppServiceErrorDomain":
      head = "\(domain) \(nsError.code)"
    default:
      head = "\(String(reflecting: type(of: error))) \(nsError.code)"
    }
    guard remaining > 1, let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? any Error
    else { return head }
    return "\(head) (underlying: \(summary(underlying, remaining: remaining - 1)))"
  }
}
