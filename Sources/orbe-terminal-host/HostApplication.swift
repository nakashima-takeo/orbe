import AppKit
import OrbePaths
import OrbeTerminalHost

@MainActor
final class HostApplication: NSObject, NSApplicationDelegate {
  private let paths: TerminalHostPaths
  private var lifetime: HostLifetime?
  private var terminationSignal: DispatchSourceSignal?

  init(_ paths: TerminalHostPaths) {
    self.paths = paths
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    receiveQuitRequests()
    // ロックを待つ間もメインスレッドを空けておく。ブロックすると、起動を頼んだ側に、起動の完了が返らない。
    DispatchQueue.global(qos: .userInitiated).async { [self, paths] in
      do throws(HostInstance.StartFailure) {
        let instance = try HostInstance.start(at: paths)
        DispatchQueue.main.async { [self] in serve(instance) }
      } catch {
        NSLog("%@", "[terminal-host] cannot start: \(error)")
        exit(1)
      }
    }
  }

  private func serve(_ instance: HostInstance) {
    let server = TerminalHostServer(instance)
    let lifetime = HostLifetime(onStop: { server.stop() }, onEnd: { exit(0) })
    self.lifetime = lifetime
    server.start(lifetime)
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
    guard let lifetime else { exit(0) }
    lifetime.quitRequested()
  }
}
