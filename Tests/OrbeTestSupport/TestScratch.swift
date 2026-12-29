import Foundation
import XCTest

public enum TestScratch {
  public static var root: URL { ignite().root }

  public static var caseDir: URL { ignite().caseDir }

  public static func addCaseHooks(begin: @escaping () -> Void, end: @escaping () -> Void) {
    ignite().addCaseHooks(begin: begin, end: end)
  }

  private nonisolated(unsafe) static var shared: Lifecycle?
  private nonisolated(unsafe) static var watchdogPipe: Pipe?

  private static func ignite() -> Lifecycle {
    if let shared { return shared }
    let dir = makeRootDirectory()
    let lifecycle = Lifecycle(root: dir, initiallyInsideCase: true)
    shared = lifecycle
    startWatchdog(removing: dir)
    XCTestObservationCenter.shared.addTestObserver(lifecycle)
    return lifecycle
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
      preconditionFailure("テスト用作業ディレクトリの作成失敗（\(template)、\(reason)）")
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
      preconditionFailure("テスト用作業ディレクトリの監視プロセスの起動失敗（\(error)）")
    }
    try? pipe.fileHandleForReading.close()
    watchdogPipe = pipe
  }

  internal final class Lifecycle: NSObject, XCTestObservation {
    let root: URL
    private var insideCase: Bool
    private var current: URL?
    private var dispensed = 0
    private var beginHooks: [() -> Void] = []
    private var endHooks: [() -> Void] = []

    init(root: URL, initiallyInsideCase: Bool = false) {
      self.root = root
      insideCase = initiallyInsideCase
    }

    var caseDir: URL {
      guard insideCase else {
        preconditionFailure(
          "TestScratch.caseDir はテストの実行中に使用してください。"
            + "複数のテストで共有するファイルは TestScratch.root 配下に配置してください。")
      }
      if let current { return current }
      dispensed += 1
      let dir = root.appendingPathComponent("c\(dispensed)", isDirectory: true)
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      current = dir
      return dir
    }

    func addCaseHooks(begin: @escaping () -> Void, end: @escaping () -> Void) {
      beginHooks.append(begin)
      endHooks.append(end)
    }

    func testCaseWillStart(_ testCase: XCTestCase) {
      precondition(
        current == nil,
        "テスト開始前に TestScratch.caseDir が割り当てられています。"
          + "クラスの setUp や静的初期化では TestScratch.root を使用してください。")
      insideCase = true
      for hook in beginHooks { hook() }
    }

    func testCaseDidFinish(_ testCase: XCTestCase) {
      for hook in endHooks { hook() }
      if let current { TestScratch.removeForcibly(current) }
      current = nil
      insideCase = false
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
      TestScratch.removeForcibly(root)
    }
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
}
