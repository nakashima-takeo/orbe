import Foundation
import XCTest

@discardableResult
public func waitUntil(
  _ seconds: TimeInterval = 5, mode: RunLoop.Mode = .default, _ condition: () throws -> Bool
) rethrows -> Bool {
  let deadline = Date().addingTimeInterval(seconds)
  while true {
    if try condition() { return true }
    guard Date() < deadline else { return false }
    RunLoop.current.run(mode: mode, before: Date().addingTimeInterval(0.005))
  }
}

@discardableResult
public func sleepUntil(_ seconds: TimeInterval, _ condition: () throws -> Bool) rethrows -> Bool {
  let deadline = Date().addingTimeInterval(seconds)
  while true {
    if try condition() { return true }
    guard Date() < deadline else { return false }
    Thread.sleep(forTimeInterval: 0.001)
  }
}

public func pumpMain(
  until condition: () -> Bool, timeout: TimeInterval = 10, mode: RunLoop.Mode = .default,
  _ message: @autoclosure () -> String = "",
  file: StaticString = #filePath, line: UInt = #line
) {
  XCTAssertTrue(
    waitUntil(timeout, mode: mode, condition), "\(timeout) 秒以内に成立しない: \(message())",
    file: file, line: line)
}

public func pumpMainOnce() {
  RunLoop.main.run(until: Date())
}

public func nextTurn(file: StaticString = #filePath, line: UInt = #line) {
  var reached = false
  DispatchQueue.main.async { reached = true }
  pumpMain(until: { reached }, "main のキューの目印", file: file, line: line)
}

public func holds(for seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
  !waitUntil(seconds) { !condition() }
}
