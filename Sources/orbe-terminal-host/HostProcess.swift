import CoreServices
import Foundation
import OrbePaths
import OrbeTerminalHost
import os

// AppKit を使わず、LaunchServices に登録しない。登録すると、macOS が優先度の最も低いスレッドを作る。
// 新しい版へ入れ替わる exec は、ほかのスレッドがすべて終わるのを待つので、Mac の負荷が高いと、
// CPU の回ってこないそのスレッドのために、シェルの出力も入力も数十秒止まる。
@MainActor
final class HostProcess: NSObject {
  private let paths: TerminalHostPaths
  private let executable: String?
  private var lifetime: HostLifetime?
  private var terminationSignal: DispatchSourceSignal?

  init(_ paths: TerminalHostPaths, executable: String?) {
    self.paths = paths
    self.executable = executable
  }

  func run(resuming handover: Int32?) -> Never {
    receiveQuitRequests()
    if let handover { resume(from: handover) } else { start() }
    CFRunLoopRun()
    fatalError("the main run loop ended")
  }

  private func start() {
    // ロックを待つ間もメインスレッドを空けておく。ブロックすると、終了の要求に応じられない。
    DispatchQueue.global(qos: .userInitiated).async { [self, paths] in
      let lock = Result { () throws(HostInstance.StartFailure) in
        try HostInstance.waitForLock(in: paths.stateDirectory)
      }
      DispatchQueue.main.async { [self] in serve(holding: lock) }
    }
  }

  // ソケットを開いてから受け付けるまでに、メインスレッドを手放さない。間に終了の要求が届くと、ソケットを消さずに終わる。
  private func serve(holding lock: Result<StateDirLock, HostInstance.StartFailure>) {
    do throws(HostInstance.StartFailure) {
      serve(try .open(holding: lock.get(), at: paths, executable: executable))
    } catch {
      HostInstance.log.error(
        """
        startup failed: \(error.logPublicSummary, privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      exit(1)
    }
  }

  private func resume(from file: Int32) {
    let file = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    guard let handover = Handover(readingFrom: file) else {
      HostInstance.log.error("cannot read the handover, exiting")
      exit(1)
    }
    let instance = HostInstance(resuming: handover, at: paths, executable: executable)
    serve(instance, resuming: handover)
  }

  private func serve(_ instance: HostInstance, resuming handover: Handover? = nil) {
    let server = TerminalHostServer(instance)
    let lifetime = HostLifetime(onStop: { server.stop() }, onEnd: { exit(0) })
    self.lifetime = lifetime
    server.start(lifetime, resuming: handover)
  }

  private func receiveQuitRequests() {
    NSAppleEventManager.shared().setEventHandler(
      self, andSelector: #selector(receiveQuit(_:reply:)),
      forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
    // CFMachPort は、受け取ったメッセージに送り手の情報を付ける。付いていないと、AEProcessMessage が処理を断る。
    let port = CFMachPortCreateWithPort(
      nil, AEGetRegisteredMachPort(),
      { _, message, _, _ in
        guard let message else { return }
        AEProcessMessage(message.assumingMemoryBound(to: mach_msg_header_t.self))
      }, nil, nil)
    CFRunLoopAddSource(
      CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
    signal(SIGTERM, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    source.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.quitRequested() }
    }
    source.resume()
    terminationSignal = source
  }

  @objc private func receiveQuit(
    _ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor
  ) {
    quitRequested()
  }

  private func quitRequested() {
    if let lifetime {
      lifetime.quitRequested()
    } else {
      exit(0)
    }
  }
}
