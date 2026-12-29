import Darwin.crt_externs
import Foundation

enum TestEnvironment {
  private nonisolated(unsafe) static var original:
    UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?

  static func setBaseline(_ changes: [String: String?]) {
    replaceEnviron(applying: changes)
  }

  static func set(_ changes: [String: String?]) {
    if original == nil { original = _NSGetEnviron().pointee }
    replaceEnviron(applying: changes)
  }

  static func restore() {
    guard let original else { return }
    _NSGetEnviron().pointee = original
    self.original = nil
  }

  private static func replaceEnviron(applying changes: [String: String?]) {
    var entries: [UnsafeMutablePointer<CChar>?] = []
    var cursor = _NSGetEnviron().pointee
    while let entry = cursor?.pointee {
      let isChanged = changes.keys.contains { strncmp(entry, "\($0)=", $0.utf8.count + 1) == 0 }
      if !isChanged { entries.append(strdup(entry)) }
      cursor = cursor?.advanced(by: 1)
    }
    for (name, value) in changes {
      if let value { entries.append(strdup("\(name)=\(value)")) }
    }
    entries.append(nil)
    let copy = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: entries.count)
    copy.initialize(from: entries, count: entries.count)
    _NSGetEnviron().pointee = copy
  }
}
