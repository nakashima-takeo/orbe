import Darwin
import Foundation

/// `kqueue`（`EVFILT_VNODE` + `O_EVTONLY`）で単一ファイルパスを非再帰監視する。
/// 対象が未存在の間は最寄り実在祖先ディレクトリを監視し、1 段下の子（`nextChild`）の出現ごとに
/// `targetPath` まで段階昇格する。全操作（`start` / イベント処理 / `cancel`）は `queue` 上で直列実行する。
final class VNodePathWatcher {
  let targetPath: String

  private let queue: DispatchQueue
  private let onChange: () -> Void
  private var source: DispatchSourceFileSystemObject?
  private var cancelled = false

  private static let fileMask: DispatchSource.FileSystemEvent = [
    .write, .extend, .attrib, .delete, .rename, .revoke,
  ]
  private static let ancestorMask: DispatchSource.FileSystemEvent = [
    .write, .delete, .rename, .revoke,
  ]
  private static let replacementMask: DispatchSource.FileSystemEvent = [
    .delete, .rename, .revoke,
  ]
  private static let maxEscalationSteps = 64

  init(targetPath: String, queue: DispatchQueue, onChange: @escaping () -> Void) {
    self.targetPath = Self.trimTrailingSlash(targetPath)
    self.queue = queue
    self.onChange = onChange
  }

  deinit {
    source?.cancel()
  }

  func start() {
    dispatchPrecondition(condition: .onQueue(queue))
    guard !cancelled, source == nil else { return }
    attach(notifyIfFile: false)
  }

  func cancel() {
    dispatchPrecondition(condition: .onQueue(queue))
    cancelled = true
    cancelSource()
  }

  private func cancelSource() {
    source?.cancel()
    source = nil
  }

  private func attach(notifyIfFile: Bool) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard !cancelled else { return }
    cancelSource()

    var shouldNotify = notifyIfFile
    for _ in 0..<Self.maxEscalationSteps {
      let fileFd = open(targetPath, O_EVTONLY)
      if fileFd >= 0 {
        installFileSource(fd: fileFd)
        if shouldNotify { onChange() }
        return
      }
      let err = errno
      guard err == ENOENT || err == ENOTDIR else { return }
      guard let ancestor = openNearestAncestor() else { return }
      let src = installAncestorSource(fd: ancestor.fd, nextChild: ancestor.nextChild)
      // open〜resume 間に 1 段下の子が作られた TOCTOU を拾い、対象到達時だけ通知する。
      if access(ancestor.nextChild, F_OK) == 0 {
        src.cancel()
        if source === src { source = nil }
        shouldNotify = true
        continue
      }
      return
    }
  }

  private func installFileSource(fd: Int32) {
    let src = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: Self.fileMask, queue: queue)
    src.setCancelHandler { close(fd) }
    src.setEventHandler { [weak self, weak src] in
      guard let self, let src, !self.cancelled, self.source === src else { return }
      if !src.data.isDisjoint(with: Self.replacementMask) {
        self.attach(notifyIfFile: false)
      }
      self.onChange()
    }
    source = src
    src.resume()
  }

  private func installAncestorSource(fd: Int32, nextChild: String) -> DispatchSourceFileSystemObject
  {
    let src = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: Self.ancestorMask, queue: queue)
    src.setCancelHandler { close(fd) }
    src.setEventHandler { [weak self, weak src] in
      guard let self, let src, !self.cancelled, self.source === src else { return }
      let replaced = !src.data.isDisjoint(with: Self.replacementMask)
      if replaced || access(nextChild, F_OK) == 0 {
        self.attach(notifyIfFile: true)
      }
    }
    source = src
    src.resume()
    return src
  }

  private func openNearestAncestor() -> (fd: Int32, nextChild: String)? {
    var child = targetPath
    while child != "/", !child.isEmpty {
      let parent = (child as NSString).deletingLastPathComponent
      if parent == child { break }
      let fd = open(parent, O_EVTONLY)
      if fd >= 0 { return (fd: fd, nextChild: child) }
      let err = errno
      guard err == ENOENT || err == ENOTDIR else { return nil }
      child = parent
    }
    return nil
  }

  private static func trimTrailingSlash(_ path: String) -> String {
    var result = path
    while result.count > 1, result.hasSuffix("/") { result.removeLast() }
    return result
  }
}
