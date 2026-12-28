import Foundation
import XCTest

public enum TestScratch {
  public static var root: URL { ignite() }

  public static var caseDir: URL {
    let root = ignite()
    guard insideCase else {
      preconditionFailure(
        "TestScratch.caseDir をテストの外（テスト終了後のクロージャ・class setUp など）で使った。"
          + "テストをまたいで使うものは TestScratch.root の下に置く")
    }
    if let current { return current }
    dispensed += 1
    let dir = root.appendingPathComponent("c\(dispensed)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    current = dir
    return dir
  }

  public private(set) nonisolated(unsafe) static var previousCaseDir: URL?

  public static func addCaseHooks(begin: @escaping () -> Void, end: @escaping () -> Void) {
    _ = ignite()
    beginHooks.append(begin)
    endHooks.append(end)
  }

  private nonisolated(unsafe) static var ignitedRoot: URL?
  private nonisolated(unsafe) static var insideCase = false
  private nonisolated(unsafe) static var current: URL?
  private nonisolated(unsafe) static var dispensed = 0
  private nonisolated(unsafe) static var beginHooks: [() -> Void] = []
  private nonisolated(unsafe) static var endHooks: [() -> Void] = []
  private nonisolated(unsafe) static var observer: Observer?
  private nonisolated(unsafe) static var watchdogPipe: Pipe?

  private static func ignite() -> URL {
    if let ignitedRoot { return ignitedRoot }
    let dir = makeRootDirectory()
    ignitedRoot = dir
    insideCase = true
    startWatchdog(removing: dir)
    let obs = Observer()
    observer = obs
    XCTestObservationCenter.shared.addTestObserver(obs)
    return dir
  }

  private static func makeRootDirectory() -> URL {
    let baseDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
    let template = baseDir.appendingPathComponent("orbe-t-XXXXXX").path
    var buffer = Array(template.utf8CString)
    var failureCode: Int32 = 0
    let created: String? = buffer.withUnsafeMutableBufferPointer { pointer in
      guard let base = pointer.baseAddress else { return nil }
      guard mkdtemp(base) != nil else {
        failureCode = errno
        return nil
      }
      return String(cString: base)
    }
    guard let created else {
      let reason = String(cString: strerror(failureCode))
      preconditionFailure("テストの作業ディレクトリを作れない（\(template)）: \(reason)")
    }
    return URL(fileURLWithPath: created, isDirectory: true)
  }

  private static func startWatchdog(removing dir: URL) {
    let pipe = Pipe()
    _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", #"read _; chmod -R u+rwx "$0" 2>/dev/null; rm -rf "$0""#, dir.path]
    process.standardInput = pipe
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      preconditionFailure("テストの作業ディレクトリの見張りを起こせない: \(error)")
    }
    try? pipe.fileHandleForReading.close()
    watchdogPipe = pipe
  }

  fileprivate static func begin() {
    precondition(
      current == nil,
      "テストの開始前に TestScratch.caseDir が配られていた（class setUp・static 初期化などテストの外で触れた）。"
        + "テストをまたいで使うものは TestScratch.root の下に置く")
    insideCase = true
    for hook in beginHooks { hook() }
  }

  fileprivate static func end() {
    for hook in endHooks { hook() }
    if let current {
      removeForcibly(current)
      previousCaseDir = current
    }
    current = nil
    insideCase = false
  }

  fileprivate static func finishBundle() {
    if let ignitedRoot { removeForcibly(ignitedRoot) }
  }

  private static func removeForcibly(_ url: URL) {
    if (try? FileManager.default.removeItem(at: url)) != nil { return }
    restoreWritePermission(url)
    try? FileManager.default.removeItem(at: url)
  }

  private static func restoreWritePermission(_ url: URL) {
    var info = stat()
    guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return }
    chmod(url.path, (info.st_mode & 0o7777) | S_IRWXU)
    let children =
      (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
    for child in children { restoreWritePermission(child) }
  }

  private final class Observer: NSObject, XCTestObservation {
    func testCaseWillStart(_ testCase: XCTestCase) { TestScratch.begin() }
    func testCaseDidFinish(_ testCase: XCTestCase) { TestScratch.end() }
    func testBundleDidFinish(_ testBundle: Bundle) { TestScratch.finishBundle() }
  }
}
