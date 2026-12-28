import AppKit
import OrbePaths
import OrbeTerminalHost

@MainActor
final class HostApplication: NSObject, NSApplicationDelegate {
  private let paths: TerminalHostPaths
  private let executable: String?
  private let handover: Int32?
  private var lifetime: HostLifetime?
  private var terminationSignal: DispatchSourceSignal?

  init(_ paths: TerminalHostPaths, executable: String?, handover: Int32?) {
    self.paths = paths
    self.executable = executable
    self.handover = handover
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    receiveQuitRequests()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    if let handover { resume(from: handover) } else { start() }
  }

  private func start() {
    // ロックを待つ間もメインスレッドを空けておく。ブロックすると、起動を頼んだ側に、起動の完了が返らない。
    DispatchQueue.global(qos: .userInitiated).async { [self, paths, executable] in
      do throws(HostInstance.StartFailure) {
        let instance = try HostInstance.start(at: paths, executable: executable)
        DispatchQueue.main.async { [self] in serve(instance) }
      } catch {
        NSLog("%@", "[terminal-host] cannot start: \(error)")
        exit(1)
      }
    }
  }

  private func resume(from file: Int32) {
    let file = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    guard let handover = Handover(readingFrom: file) else {
      NSLog("%@", "[terminal-host] cannot read the handover, exiting")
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
    // NSApplication の既定の処理は、画面側がつながっていてもプロセスを終える。中止すると答えると、ログアウトが止まる。
    NSAppleEventManager.shared().setEventHandler(
      self, andSelector: #selector(receiveQuit(_:reply:)),
      forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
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
    } else if handover == nil {
      exit(0)
    }
  }
}
